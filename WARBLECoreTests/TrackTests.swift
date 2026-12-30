import Foundation
import Testing
import simd
@testable import WARBLECore

private let trackIDs = TrackCatalog.blueprints.map(\.id)

private extension TrackGeometry {
    /// The hairpin whose dividing wall this sample's inside rail is, if any:
    /// the U-turn's span plus `hairpinMargin` either end, where the inside
    /// rail runs up one side of a wall and back down the other. That wall
    /// doubles back on purpose; `HairpinTests` check it holds.
    func hairpinWall(_ index: Int) -> (piece: Int, side: RailSide)? {
        let s = samples[index].arcLength
        for (piece, laid) in blueprint.pieces.enumerated() {
            guard let left = laid.shape.uTurnLeft else { continue }
            let span = pieceSpans[piece]
            var gap = s - (span.lowerBound + span.upperBound) / 2
            gap -= totalLength * (gap / totalLength).rounded()
            if abs(gap) <= (span.upperBound - span.lowerBound) / 2 + TrackGeometry.hairpinMargin {
                return (piece, left ? .left : .right)
            }
        }
        return nil
    }
}

/// A spot on a track: `offset` is signed, positive left of travel.
private struct Spot {
    let index: Int
    let point: SIMD2<Double>
    let tangent: SIMD2<Double>
    let normal: SIMD2<Double>

    init(_ track: TrackGeometry, arc: Double, offset: Double = 0) {
        index = track.sampleIndex(atArcLength: arc)
        let sample = track.samples[index]
        tangent = sample.tangent
        normal = sample.normal
        point = sample.point + sample.normal * offset
    }
}

private extension TrackEngine {
    /// Drops a ship somewhere mid-race, as if it had flown there.
    mutating func place(_ car: Int, at position: SIMD2<Double>, velocity: SIMD2<Double>, heading: Double? = nil) {
        let placement = track.placement(of: position)
        state.cars[car].position = position
        state.cars[car].velocity = velocity
        state.cars[car].heading = heading ?? atan2(velocity.y, velocity.x)
        state.cars[car].sampleIndex = placement.sampleIndex
        state.cars[car].lastProgress = placement.progress
        state.cars[car].lapProgress = placement.progress
        state.phase = .racing
    }
}

private func engine(_ id: String, rivals: Int = 0, _ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> TrackEngine {
    var configuration = TrackConfiguration()
    configuration.rivalCount = rivals
    tweak(&configuration)
    return TrackEngine(track: id == flatTrack ? stockOval : TrackCatalog.track(id: id), configuration: configuration, laps: 2)
}

/// The top straight of the Oval: dead straight in the middle.
private let flatTrack = "oval"
/// The Oval as laid out in code, not Ian's reshape in Tracks/oval.json:
/// the rail tests need its plain straight and its kickers.
private let stockOval = TrackGeometry(blueprint: TrackCatalog.templates.first { $0.id == flatTrack }!)
private let flatPiece = 4

private func flatMiddle(_ track: TrackGeometry) -> Double {
    let span = track.pieceSpans[flatPiece]
    return (span.lowerBound + span.upperBound) / 2
}

private func strikes(_ events: [TrackEvent]) -> [(car: Int, position: SIMD2<Double>, severity: Double, angle: Double, speed: Double)] {
    events.compactMap {
        if case let .railStrike(car, position, severity, angle, speed) = $0 { return (car, position, severity, angle, speed) }
        return nil
    }
}

// MARK: - Geometry

@Suite("Track geometry")
struct TrackGeometryTests {
    @Test("Every track closes with no kink and turns whole laps", arguments: trackIDs)
    func closes(id: String) {
        let track = TrackCatalog.track(id: id)
        let count = track.samples.count
        #expect(count > 800)
        let longest = track.segmentLength.max() ?? 0
        #expect(longest < 0.03)
        #expect(track.segmentLength.last! < longest * 1.5)
        var turned = 0.0
        for index in 0 ..< count {
            let a = track.samples[index].tangent
            let b = track.samples[(index + 1) % count].tangent
            let turn = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b))
            #expect(abs(turn) < 0.12, "kink at \(index)")
            turned += turn
        }
        let laps = (turned / (2 * .pi)).rounded()
        #expect(abs(turned - laps * 2 * .pi) < 1e-6)
        // Only a track with a bridge may cross itself.
        #expect(laps == 1 || track.hasBridges, "\(id) turns \(laps) laps with no bridge")
    }

    @Test("A bridge ramps up, stays up over the crossing, and comes back down", arguments: ["crossover", "lasso"])
    func bridgeRamps(id: String) {
        let track = TrackCatalog.track(id: id)
        #expect(track.hasBridges)
        #expect(track.height[0] == 0)
        for index in track.samples.indices {
            let next = (index + 1) % track.samples.count
            #expect(abs(track.height[next] - track.height[index]) < 0.1, "height steps at \(index)")
        }
        // The front leg and the bridge cross: one of each, nowhere in between.
        var crossings = 0
        for i in track.samples.indices where !track.isRaised(i) {
            for j in track.samples.indices where track.isRaised(j) {
                let along = abs(track.samples[i].arcLength - track.samples[j].arcLength)
                guard min(along, track.totalLength - along) > 1.2,
                      simd_distance(track.samples[i].point, track.samples[j].point) < 0.02 else { continue }
                crossings += 1
                #expect(track.height[i] == 0 && track.height[j] == 1, "crossing on a ramp at \(i), \(j)")
            }
        }
        #expect(crossings > 0)
    }

    @Test("A corner tighter than the lane pinches its inside wall instead of folding")
    func tightCornerPinches() {
        // Nine ships wide round 0.3 radius corners: unpinched, the inside wall
        // would sit half again past each corner's centre.
        let hw = 0.45
        let track = TrackGeometry(blueprint: TrackBlueprint(id: "pinch", name: "Pinch", blurb: "", pieces: [
            .straight(4, hw), .left(0.3, 90, hw), .flex(hw), .left(0.3, 90, hw),
            .flex(hw), .left(0.3, 90, hw), .straight(0.3, hw), .left(0.3, 90, hw),
        ]))
        let count = track.samples.count
        var worst = Double.greatestFiniteMagnitude
        for index in 0 ..< count {
            let next = (index + 1) % count
            let rail = { (i: Int) in
                track.samples[i].point + track.samples[i].normal * (track.halfWidth(.left, index: i) + TrackGeometry.bendCap)
            }
            worst = min(worst, simd_dot(rail(next) - rail(index), track.samples[index].tangent) / track.segmentLength[index])
        }
        #expect(worst > 0.1, "inside wall folds: \(worst)")
        let apex = Spot(track, arc: (track.pieceSpans[1].lowerBound + track.pieceSpans[1].upperBound) / 2).index
        #expect(track.leftWidth[apex] < 0.3, "inside wall did not pinch: \(track.leftWidth[apex])")
        #expect(abs(track.rightWidth[apex] - hw) < 1e-9, "outside wall moved: \(track.rightWidth[apex])")
        let straight = Spot(track, arc: 2).index
        #expect(abs(track.leftWidth[straight] - hw) < 1e-9, "pinch leaked onto the straight")
    }

    @Test("Rails never fold back on themselves, even bent all the way out", arguments: trackIDs)
    func railsNeverFold(id: String) {
        let track = TrackCatalog.track(id: id)
        let count = track.samples.count
        for side in RailSide.allCases {
            var worst = Double.greatestFiniteMagnitude
            for index in 0 ..< count {
                let next = (index + 1) % count
                let width = { (i: Int) in track.halfWidth(side, index: i) + TrackGeometry.bendCap }
                let here = track.samples[index].point + track.samples[index].normal * (side.sign * width(index))
                let there = track.samples[next].point + track.samples[next].normal * (side.sign * width(next))
                let forward = simd_dot(there - here, track.samples[index].tangent) / track.segmentLength[index]
                if track.hairpinWall(index)?.side == side { continue }
                worst = min(worst, forward)
            }
            #expect(worst > 0.1, "\(id) \(side) rail folds: \(worst)")
        }
    }

    @Test("No stretch of track comes within reach of another", arguments: trackIDs)
    func neverTouchesItself(id: String) {
        let track = TrackCatalog.track(id: id)
        let count = track.samples.count
        // Each stretch reaches out only with the wall facing the other, and
        // only as far as that wall sticks out towards it: a hairpin's pinched
        // inside walls count, and a wide lane running on past itself doesn't.
        func wall(_ i: Int, towards gap: SIMD2<Double>) -> SIMD2<Double> {
            let sample = track.samples[i]
            let side: RailSide = simd_dot(gap, sample.normal) >= 0 ? .left : .right
            return sample.point + sample.normal * (side.sign * track.halfWidth(side, index: i))
        }
        var worst = Double.greatestFiniteMagnitude
        var worstAt = (0, 0)
        for i in 0 ..< count {
            for j in (i + 1) ..< count {
                let along = track.samples[j].arcLength - track.samples[i].arcLength
                guard min(along, track.totalLength - along) > 1.2 else { continue }
                // A bridge deck over the road below is meant to cross it:
                // whatever the engine keeps apart as two levels.
                guard track.sameLevel(i, j) else { continue }
                // Either side of one hairpin's dividing wall is meant to be close.
                if let a = track.hairpinWall(i), let b = track.hairpinWall(j), a.piece == b.piece { continue }
                let gap = track.samples[j].point - track.samples[i].point
                guard simd_length(gap) > 1e-9 else { continue }
                let clearance = simd_dot(wall(j, towards: -gap) - wall(i, towards: gap), simd_normalize(gap))
                    - 2 * TrackGeometry.bendCap
                if clearance < worst {
                    worst = clearance
                    worstAt = (i, j)
                }
            }
        }
        #expect(worst > 0.06, "\(id): clearance \(worst) between samples \(worstAt)")
    }

    // Widths vary piece to piece now (tapers and pinches from the Track
    // Builder). A choke may be single file, but a ship must always get through.
    // Superpent (Serpent reshaped) opens to 27 ships across, on purpose;
    // Koru's handles open its last flex into a 39-ship bay; Shave Ice opens to 38.
    @Test("Every track lets a ship through and stays under twenty-eight ships wide", arguments: trackIDs)
    func widthsStayInLanes(id: String) {
        let track = TrackCatalog.track(id: id)
        let hull = TrackConfiguration().shipRadius * 2
        let widest: Double = id == "koru" || id == "shaveice" ? 40 : 28
        #expect(track.narrowestHalfWidth * 2 >= hull, "\(id): narrower than a ship")
        #expect(track.widestHalfWidth * 2 <= hull * widest, "\(id): \(track.widestHalfWidth * 2 / hull) ships wide")
    }

    @Test("Placement near the last known sample stays on its own stretch", arguments: trackIDs)
    func windowedPlacement(id: String) {
        let track = TrackCatalog.track(id: id)
        let count = track.samples.count
        let radius = TrackConfiguration().shipRadius
        for index in 0 ..< count {
            // Hard on a hairpin's wall the other lane is as near as this one.
            for side in RailSide.allCases where track.hairpinWall(index)?.side != side {
                let offset = side.sign * (track.halfWidth(side, index: index) + TrackGeometry.bendCap - radius)
                let point = track.samples[index].point + track.samples[index].normal * offset
                let windowed = track.placement(of: point, near: index)
                var drift = abs(windowed.sampleIndex - index)
                drift = min(drift, count - drift)
                #expect(drift <= 3, "\(id) sample \(index) \(side): snapped \(drift) samples away")
                #expect(abs(windowed.offset - offset) < 0.01)
                let full = track.placement(of: point)
                #expect(simd_distance(full.closest, point) <= simd_distance(windowed.closest, point) + 1e-9)
            }
        }
    }

    @Test("A dent eases out either side, wraps past the line, and stops at the cap")
    func dents() {
        let track = stockOval
        let count = track.samples.count
        var dents = RailDeformation(sampleCount: count)
        dents.bend(.left, around: 0, by: 0.01, radius: 0.12, cap: 0.05, track: track)
        #expect(abs(dents.amount(.left, at: 0) - 0.01) < 1e-12)
        #expect(dents.amount(.left, at: count - 2) > 0)
        #expect(dents.amount(.left, at: 2) > 0)
        #expect(dents.amount(.left, at: 2) < 0.01)
        #expect(dents.amount(.left, at: 20) == 0)
        #expect(dents.amount(.right, at: 0) == 0)
        #expect(dents.revision == 1)
        for _ in 0 ..< 20 {
            dents.bend(.left, around: 0, by: 0.01, radius: 0.12, cap: 0.05, track: track)
        }
        #expect(dents.deepest == 0.05)
        #expect(dents.revision == 21)
        #expect(track.halfWidth(.left, index: 0, deformation: dents) == track.leftWidth[0] + 0.05)
    }

    @Test("The grid sits behind the line, on the tarmac, clear of itself", arguments: trackIDs)
    func grid(id: String) {
        var configuration = TrackConfiguration()
        configuration.rivalCount = 3
        let race = TrackEngine(track: TrackCatalog.track(id: id), configuration: configuration)
        let cars = race.state.cars
        #expect(cars.count == 4)
        for (index, car) in cars.enumerated() {
            #expect(car.lapProgress < 0)
            let placement = race.track.placement(of: car.position)
            let side: RailSide = placement.offset >= 0 ? .left : .right
            #expect(abs(placement.offset) < race.track.halfWidth(side, at: placement) - configuration.shipRadius)
            for other in cars[(index + 1)...] {
                #expect(simd_distance(car.position, other.position) > configuration.shipRadius * 2.5)
            }
        }
        // The pilot starts at the back.
        #expect(cars[1...].allSatisfy { $0.lapProgress > cars[0].lapProgress })
    }
}

// MARK: - Physics

@Suite("Flight and contact")
struct TrackPhysicsTests {
    @Test("With no gravity and no grip, a ship under cruise coasts forever")
    func coasts() {
        var race = engine(flatTrack)
        let spot = Spot(race.track, arc: flatMiddle(race.track) - 0.1)
        race.place(0, at: spot.point, velocity: spot.tangent * 0.5)
        for _ in 0 ..< 48 {
            race.step(input: .idle(tick: 0))
            #expect(race.lastEvents.isEmpty)
        }
        #expect(abs(race.state.player.speed - 0.5) < 1e-12)
        #expect(abs(simd_distance(race.state.player.position, spot.point) - 0.2) < 1e-9)
    }

    @Test("Full burn settles at terminal speed; a wreck settles lower; coasting keeps every bit of it")
    func terminalSpeed() {
        let configuration = TrackConfiguration()
        let burn = PlayerInput(tick: 0, torque: 0, thrust: true, fire: false, tractor: false)
        var ship = CarState(position: .zero, heading: 0, sampleIndex: 0)
        for _ in 0 ..< 2400 { ship = TrackEngine.fly(ship, control: burn, configuration: configuration) }
        #expect(abs(ship.speed - configuration.terminalSpeed) < 0.01)

        var wreck = CarState(position: .zero, heading: 0, sampleIndex: 0)
        wreck.damage = 1
        for _ in 0 ..< 2400 { wreck = TrackEngine.fly(wreck, control: burn, configuration: configuration) }
        let wreckTerminal = configuration.terminalSpeed * configuration.powerAtWreck
        #expect(abs(wreck.speed - wreckTerminal) < 0.01)

        // Wrecked at full speed, the ship is down to the wreck's speed within a second.
        var hit = ship
        hit.damage = 1
        for _ in 0 ..< 120 { hit = TrackEngine.fly(hit, control: burn, configuration: configuration) }
        #expect(abs(hit.speed - wreckTerminal) < 0.02, "still \(hit.speed) against \(wreckTerminal)")

        // Off the gas at terminal: zero drag, so lifting to fire is free.
        let flatOut = ship.speed
        for _ in 0 ..< 2400 { ship = TrackEngine.fly(ship, control: .idle(tick: 0), configuration: configuration) }
        #expect(abs(ship.speed - flatOut) < 1e-12)

        // Only speed past terminal -- a kicker, a launch -- bleeds back.
        var flung = CarState(position: .zero, heading: 0, velocity: SIMD2(configuration.terminalSpeed + 1, 0), sampleIndex: 0)
        for _ in 0 ..< 600 { flung = TrackEngine.fly(flung, control: .idle(tick: 0), configuration: configuration) }
        #expect(abs(flung.speed - configuration.terminalSpeed) < 0.01)
    }

    @Test("A glance settles onto the rail, keeps its speed and costs no hull")
    func glance() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
        let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
        race.place(0, at: spot.point, velocity: spot.tangent * 1.0 - spot.normal * 0.2)
        var events: [TrackEvent] = []
        for _ in 0 ..< 6 {
            race.step(input: .idle(tick: 0))
            events += race.lastEvents
        }
        let hits = strikes(events)
        #expect(hits.count == 1)
        let car = race.state.player
        #expect(car.damage == 0)
        // A plain rail scrapes a little off every tick it is ridden, and no more.
        let along = simd_dot(car.velocity, spot.tangent)
        let scrape = race.configuration.railScrape * race.configuration.stepDuration * 6
        #expect(along <= 1.0 + 1e-6)
        #expect(along > 1.0 - scrape - 1e-3)
        #expect(abs(simd_dot(car.velocity, spot.normal) - 0.2 * race.configuration.glanceRestitution) < 1e-3)
        #expect(race.state.deformation.deepest < 0.001)
    }

    @Test("Nose first into a rail is dead and hurts the hull, and the rail stays put")
    func headOn() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
        let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
        race.place(0, at: spot.point, velocity: -spot.normal * 1.0)
        var events: [TrackEvent] = []
        for _ in 0 ..< 6 {
            race.step(input: .idle(tick: 0))
            events += race.lastEvents
        }
        let hits = strikes(events)
        #expect(hits.count == 1)
        #expect((hits.first?.severity ?? 0) > 0.8)
        let car = race.state.player
        let configuration = race.configuration
        #expect(abs(car.damage - (1.0 - TrackEngine.damageThreshold) * configuration.damagePerHit) < 1e-9)
        // Less the impact soak (since sim 99) a 1.0 square hit takes.
        let soak = TrackEngine.impactSoak(into: 1, sine: 1, configuration: configuration)
        #expect(soak > 0 && soak < 0.1)
        #expect(abs(simd_dot(car.velocity, spot.normal) - configuration.headOnRestitution * (1 - soak)) < 1e-3)
        #expect(race.state.deformation.deepest == 0)
    }

    @Test("A strike reports the angle it came in at, so the hand can go by it")
    func strikeAngle() {
        // The haptic band is cut from this number and nothing else: the
        // head-on term inside `severity` saturates around 58 degrees, so a
        // 60-degree clip and a square hit are one value there. Here they
        // are not.
        func reportedAngle(velocity: (SIMD2<Double>, SIMD2<Double>) -> SIMD2<Double>) -> Double? {
            var race = engine(flatTrack)
            let track = race.track
            let arc = flatMiddle(track)
            let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
            let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
            race.place(0, at: spot.point, velocity: velocity(spot.tangent, spot.normal))
            var events: [TrackEvent] = []
            for _ in 0 ..< 6 {
                race.step(input: .idle(tick: 0))
                events += race.lastEvents
            }
            return strikes(events).first?.angle
        }

        // Square into the rail.
        #expect(abs((reportedAngle { _, normal in -normal * 1.0 } ?? 0) - 1.0) < 1e-3)
        // Forty-five degrees: equal parts along the rail and into it.
        #expect(abs((reportedAngle { tangent, normal in tangent - normal } ?? 0) - 0.5.squareRoot()) < 1e-3)
        // A shallow scrape.
        let glance = reportedAngle { tangent, normal in tangent * 1.0 - normal * 0.2 } ?? 0
        #expect(abs(glance - 0.2 / (1.04 as Double).squareRoot()) < 1e-3)
    }

    @Test("An oblique hit costs no hull, and the rail stays put")
    func obliqueHit() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
        let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
        // Ratio of into-rail speed to total speed is 0.6 here — square enough
        // to be well past the "glance" test's shallow angle, but nowhere
        // near the nose-first hit below.
        race.place(0, at: spot.point, velocity: spot.tangent * 1.0 - spot.normal * 0.75)
        var events: [TrackEvent] = []
        for _ in 0 ..< 6 {
            race.step(input: .idle(tick: 0))
            events += race.lastEvents
        }
        let hits = strikes(events)
        #expect(hits.count == 1)
        let car = race.state.player
        #expect(car.damage == 0)
        #expect(race.state.deformation.deepest == 0)
    }

    @Test("Damage never heals and saps thrust and steering, down to the floor")
    func damageIsPermanent() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
        let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
        race.place(0, at: spot.point, velocity: -spot.normal * 1.0)
        for _ in 0 ..< 600 { race.step(input: .idle(tick: 0)) }
        let damage = race.state.player.damage
        #expect(damage > 0.1)

        let configuration = race.configuration
        let power = configuration.power(damage: damage)
        let full = PlayerInput(tick: 0, torque: 1, thrust: true, fire: false, tractor: false)
        var ship = CarState(position: .zero, heading: 0, sampleIndex: 0)
        ship.damage = damage
        ship = TrackEngine.fly(ship, control: full, configuration: configuration)
        let dt = configuration.stepDuration
        let turned = configuration.torqueRate * configuration.steering(damage: damage) * dt
            + configuration.wobble(damage: damage, lapClock: dt) * dt
        #expect(abs(ship.heading - turned) < 1e-12)
        #expect(abs(ship.speed - configuration.thrustAcceleration * power * dt) < 1e-6)
        #expect(configuration.power(damage: 5) == configuration.powerAtWreck)
    }

    @Test("Hammering one spot wears the hull to the cap and leaves the rail straight")
    func dentsStay() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        var reported = 0
        for _ in 0 ..< 12 {
            let index = track.sampleIndex(atArcLength: arc)
            let width = track.halfWidth(.right, index: index, deformation: race.state.deformation)
            let spot = Spot(track, arc: arc, offset: -(width - race.configuration.shipRadius - 0.002))
            race.place(0, at: spot.point, velocity: -spot.normal * 1.5)
            for _ in 0 ..< 4 {
                race.step(input: .idle(tick: 0))
                reported += strikes(race.lastEvents).count
            }
        }
        #expect(reported == 12)
        #expect(race.state.deformation.deepest == 0)
        #expect(race.state.deformation.revision == 0)
        #expect(race.state.player.damage == 1)
    }

    @Test(
        "A rhythm section at full burn throws the ship off the rail",
        arguments: [("serpent", 0), ("claw", 23)]
    )
    func rhythm(id: String, piece: Int) {
        var race = engine(id)
        let track = race.track
        let span = track.pieceSpans[piece]
        let startArc = span.lowerBound + 0.05
        let startIndex = track.sampleIndex(atArcLength: startArc)
        let width = track.halfWidth(.right, index: startIndex)
        let spot = Spot(track, arc: startArc, offset: -(width - race.configuration.shipRadius - 0.001))
        let heading = atan2(spot.tangent.y, spot.tangent.x)
        race.place(0, at: spot.point, velocity: spot.tangent * race.configuration.terminalSpeed, heading: heading)
        let burn = PlayerInput(tick: 0, torque: 0, thrust: true, fire: false, tractor: false)
        var lastTouch: (time: Double, side: RailSide)?
        var crossings: [Double] = []
        var reported = 0
        var peakLateral = 0.0
        var time = 0.0
        // Stop short of the exit corner: a packed track turns hard right after.
        while track.samples[race.state.player.sampleIndex].arcLength < span.upperBound - 0.3, time < 5 {
            race.step(input: burn)
            time += race.configuration.stepDuration
            reported += strikes(race.lastEvents).count
            let car = race.state.player
            peakLateral = max(peakLateral, abs(simd_dot(car.velocity, track.samples[car.sampleIndex].normal)))
            guard car.railContact else { continue }
            let side: RailSide = car.railOffset >= 0 ? .left : .right
            if let lastTouch, lastTouch.side != side {
                crossings.append(time - lastTouch.time)
            }
            lastTouch = (time, side)
        }
        print("rhythm \(id)#\(piece): \(reported) reported, crossings \(crossings.map { String(format: "%.2f", $0) }), peak lateral \(String(format: "%.2f", peakLateral)), damage \(race.state.player.damage)")
        // Tracks are nine ships wide, so a kicker throws the ship off its rail
        // and out into the road rather than all the way to the far wall.
        #expect(peakLateral > 0.4, "\(id): the kicker never threw the ship off the rail")
        #expect(race.state.player.damage == 0, "\(id): riding a rhythm section should not wreck the hull")
    }

    /// Ian 2026-12-26: "completely get rid of kickers. I think they're dumb."
    /// The cases stay, so a saved track that has them still opens.
    @Test("Kickers press no rail")
    func kickersAreGone() {
        for warble in [TrackBlueprint.Warble.alternating(wavelength: 0.5, depth: 0.1), .whoops(wavelength: 0.5, depth: 0.1)] {
            #expect(stride(from: 0, through: 4, by: 0.05).allSatisfy { TrackGeometry.kick(warble, at: $0, along: 4) == (0, 0) })
        }
    }

    @Test("Hugging a toothed wall is a nose-first hit that throws the ship off it")
    func teethPunishTheInsideLine() {
        let hw = 0.45
        let teeth = TrackBlueprint.Warble.teeth(side: .left, spacing: 0.35, depth: 0.06)
        let track = TrackGeometry(blueprint: TrackBlueprint(id: "teeth", name: "Teeth", blurb: "", pieces: [
            .straight(4, hw, teeth), .left(1.25, 90, hw), .flex(hw), .left(1.25, 90, hw),
            .flex(hw), .left(1.25, 90, hw), .straight(0.3, hw), .left(1.25, 90, hw),
        ]))
        var configuration = TrackConfiguration()
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 2)
        // Riding the base line of the teeth, so the next face is dead ahead.
        let spot = Spot(track, arc: 1.0, offset: hw - configuration.shipRadius - 0.001)
        race.place(0, at: spot.point, velocity: spot.tangent * configuration.terminalSpeed, heading: atan2(spot.tangent.y, spot.tangent.x))
        let coast = PlayerInput(tick: 0, torque: 0, thrust: false, fire: false, tractor: false)
        var thrownOff = 0.0
        var hardest = 0.0
        for _ in 0 ..< 60 {
            race.step(input: coast)
            hardest = max(hardest, strikes(race.lastEvents).map(\.severity).max() ?? 0)
            let car = race.state.player
            thrownOff = max(thrownOff, -simd_dot(car.velocity, track.samples[car.sampleIndex].normal))
        }
        #expect(hardest > 0.6, "tooth face was a glance: severity \(hardest)")
        #expect(race.state.player.damage > 0, "tooth face did no damage")
        #expect(thrownOff > 0.6, "tooth did not throw the ship off the wall: \(thrownOff)")
    }

    /// Two ships nose to tail on the Oval's flat straight, both at `speed`,
    /// the front one `across` off the back one's line.
    private func chase(gap: Double = 0.4, across: Double = 0, speed: Double = 1.0) -> TrackEngine {
        var race = engine(flatTrack, rivals: 1)
        let middle = flatMiddle(race.track)
        let back = Spot(race.track, arc: middle - gap / 2)
        let front = Spot(race.track, arc: middle + gap / 2, offset: across)
        race.place(0, at: back.point, velocity: back.tangent * speed)
        race.place(1, at: front.point, velocity: front.tangent * speed)
        return race
    }

    /// Momentum in a moving reference frame, used to verify the rope's equal
    /// and opposite pull. Laser bolts intentionally do not use this rule:
    /// their impact is an arcade energy impulse, not thrown hull mass.
    private func momentum(_ race: TrackEngine, speed: Double = 1.0) -> SIMD2<Double> {
        let frame = Spot(race.track, arc: flatMiddle(race.track)).tangent * speed
        let bolts = race.state.bolts.reduce(SIMD2<Double>.zero) { $0 + ($1.velocity - frame) * race.configuration.boltMass }
        return race.state.cars.reduce(bolts) { $0 + $1.velocity - frame }
    }

    @Test("A fast laser bolt leaves its shooter on their line")
    func boltDoesNotSlowShooter() {
        var race = chase()
        let speed = race.state.cars[0].speed
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, fire: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.bolts.count == 1)
        #expect(abs(speed - race.state.cars[0].speed) < 1e-9)
        #expect(race.configuration.boltSpeed > 7)
    }

    /// Two ships on the flat, `gap` apart, the back one flying forward at
    /// `speed` and the front one at `other` (negative: flying back at it).
    private func meeting(speed: Double, other: Double, crashOut: Bool = true) -> TrackEngine {
        // The limits are pinned here, not read from the engine's defaults:
        // these tests check what Crash Out does at a limit, and the limits
        // themselves are tuning (build 133 raised them to 4.25 and 2.35).
        var race = engine(flatTrack, rivals: 1) {
            $0.crashOutEnabled = crashOut
            $0.crashOutClosingSpeed = 1.5
            $0.crashOutWallSpeed = 1.5
        }
        let middle = flatMiddle(race.track)
        let back = Spot(race.track, arc: middle - 0.08)
        let front = Spot(race.track, arc: middle + 0.08)
        race.place(0, at: back.point, velocity: back.tangent * speed)
        race.place(1, at: front.point, velocity: front.tangent * other)
        return race
    }

    private func fly(_ race: inout TrackEngine, ticks: Int = 60) -> [TrackEvent] {
        var events: [TrackEvent] = []
        for _ in 0 ..< ticks {
            race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
            events += race.lastEvents
        }
        return events
    }

    @Test("Crash Out: a head-on at speed blows up both ships, and the pilot's race ends there")
    func crashOutHeadOn() {
        var race = meeting(speed: 1.2, other: -1.2)
        let events = fly(&race)
        #expect(race.state.cars[0].wrecked && race.state.cars[1].wrecked)
        #expect(events.filter { if case .carWrecked = $0 { return true }; return false }.count == 2)
        let debrisVelocities = events.compactMap { event -> SIMD2<Double>? in
            guard case let .carWrecked(_, _, velocity, _) = event else { return nil }
            return velocity
        }
        #expect(debrisVelocities.contains { $0.x > 1 }, "the forward-moving ship keeps its crash direction")
        #expect(debrisVelocities.contains { $0.x < -1 }, "the oncoming ship keeps its crash direction")
        #expect(events.contains { if case .raceFinished = $0 { return true }; return false })
        #expect(race.state.phase == .finished)
        let parked = race.state.cars[1].position
        _ = fly(&race, ticks: 30)
        #expect(race.state.cars[1].position == parked, "a wreck moved")
    }

    @Test("Crash Out spares a slow hit and a race with it off, and says how close each came")
    func crashOutSpares() {
        var slow = meeting(speed: 0.5, other: -0.5)
        let events = fly(&slow)
        #expect(!slow.state.cars.contains { $0.wrecked })
        let shares = events.compactMap { if case let .impact(0, share) = $0 { return share }; return nil }
        #expect(shares.count == 1)
        #expect(abs((shares.first ?? 0) - 1.0 / slow.configuration.crashOutClosingSpeed) < 0.05)
        var off = meeting(speed: 1.2, other: -1.2, crashOut: false)
        let quiet = fly(&off)
        #expect(!off.state.cars.contains { $0.wrecked })
        #expect(!quiet.contains { if case .impact = $0 { return true }; return false })
    }

    @Test("Crash Out takes any hard hit: a rear-ender at speed wrecks both")
    func crashOutRearEnd() {
        var rearEnd = meeting(speed: 2.4, other: 0.2)
        _ = fly(&rearEnd)
        #expect(rearEnd.state.cars.allSatisfy { $0.wrecked })
    }

    /// The pilot alone on the flat, flying `along` down the lane and `into`
    /// straight at the left rail.
    private func railRun(along: Double, into: Double, ticks: Int = 240) -> (TrackEngine, [TrackEvent]) {
        var race = engine(flatTrack) {
            $0.crashOutEnabled = true
            $0.crashOutClosingSpeed = 1.5
            $0.crashOutWallSpeed = 1.5
        }
        let spot = Spot(race.track, arc: flatMiddle(race.track))
        race.place(0, at: spot.point, velocity: spot.tangent * along + spot.normal * into)
        var events: [TrackEvent] = []
        for _ in 0 ..< ticks {
            race.step(input: .idle(tick: 0))
            events += race.lastEvents
        }
        return (race, events)
    }

    @Test("Crash Out: square into a rail too fast blows the ship up where it hit")
    func crashOutWallSlam() {
        let (race, events) = railRun(along: 0.3, into: 3.0)
        #expect(race.state.cars[0].wrecked)
        #expect(race.state.phase == .finished)
        #expect(events.contains { if case .carWrecked(0, _, _, _) = $0 { return true }; return false })
        #expect(events.contains { if case let .impact(0, share) = $0 { return share > 1 }; return false })
    }

    @Test("Crash Out: a fast glance off a rail never counts")
    func crashOutWallGlance() {
        // Only as far as the glance: coasting on, the banked corner after
        // the flat draws the ship down into its inside rail.
        let (race, events) = railRun(along: 1.8, into: 0.5, ticks: 150)
        #expect(!race.state.cars[0].wrecked)
        #expect(!strikes(events).isEmpty)
        #expect(!events.contains { if case .impact = $0 { return true }; return false })
    }

    @Test("With wreck-at-full on, a hull worn to 100% blows up; off, it flies on")
    func wreckAtFullDamage() {
        var race = engine(flatTrack) { $0.wreckAtFullDamage = true }
        let spot = Spot(race.track, arc: flatMiddle(race.track))
        race.place(0, at: spot.point, velocity: spot.tangent * 0.5)
        race.state.cars[0].damage = 1
        race.step(input: .idle(tick: 0))
        #expect(race.state.cars[0].wrecked)
        #expect(race.lastEvents.contains { if case .carWrecked(0, _, _, _) = $0 { return true }; return false })

        var off = engine(flatTrack)
        off.place(0, at: spot.point, velocity: spot.tangent * 0.5)
        off.state.cars[0].damage = 1
        off.step(input: .idle(tick: 0))
        #expect(!off.state.cars[0].wrecked)
    }

    @Test("The Crash Out limits and wreck-at-full reach the engine, the last only with hull damage on")
    func crashOutTuningReachesTheEngine() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.crashOutWallSpeed = 2.1
        tuning.crashOutShipSpeed = 0.9
        tuning.hullDamage = false
        tuning.wreckAtFullDamage = true
        #expect(tuning.configuration.crashOutWallSpeed == 2.1)
        #expect(tuning.configuration.crashOutClosingSpeed == 0.9)
        #expect(!tuning.configuration.wreckAtFullDamage)
        tuning.hullDamage = true
        #expect(tuning.configuration.wreckAtFullDamage)
    }

    @Test("A wreck is ranked by how far it got")
    func wreckKeepsItsPlace() {
        var race = meeting(speed: 1.2, other: -1.2)
        race.state.cars[1].lapProgress = race.state.cars[0].lapProgress + 0.5
        _ = fly(&race)
        #expect(race.state.cars.allSatisfy { $0.wrecked })
        #expect(race.state.standings == [1, 0])
    }

    @Test("A held pad is one shot, and the pad is dead for the refire time after it")
    func boltFiresOnThePress() {
        var race = chase(gap: 3)
        for _ in 0 ..< 20 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, fire: true), rivalInputs: [.idle(tick: 0)])
        }
        #expect(race.state.bolts.count == 1)
        race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, fire: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.bolts.count == 1, "refired inside the refire time")
    }

    @Test("A bolt that lands hands over its momentum and leaves the target turning")
    func boltSkews() {
        var race = chase(across: 0.02)
        let targetSpeed = race.state.cars[1].speed
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, fire: true), rivalInputs: [.idle(tick: 0)])
        var hit = false
        var impactSpeed: Double?
        for _ in 0 ..< 80 {
            race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
            if race.lastEvents.contains(where: { if case .boltHit(0, 1, _) = $0 { return true }; return false }) {
                hit = true
                impactSpeed = race.state.cars[1].speed
                break
            }
        }
        #expect(hit)
        #expect(race.state.bolts.isEmpty)
        #expect((impactSpeed ?? 0) > targetSpeed + 2, "the laser bolt should launch its target")
        #expect(abs(race.state.cars[1].spin) > 0.2, "the laser bolt should leave the target spinning")
    }

    @Test("A bolt dies on the rail")
    func boltDiesOnTheRail() {
        var race = chase(gap: 3)
        race.state.cars[0].heading += .pi / 2
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, fire: true), rivalInputs: [.idle(tick: 0)])
        for _ in 0 ..< 60 { race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)]) }
        #expect(race.state.bolts.isEmpty)
        #expect(race.state.cars[1].spin == 0)
    }

    @Test("The beam is a thread: half a hull off the line catches, a full hull misses")
    func ropeCatchesAGraze() {
        let radius = TrackConfiguration().shipRadius
        let press = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        var graze = chase(across: radius * 0.4)
        graze.step(input: press, rivalInputs: [.idle(tick: 0)])
        #expect(graze.lastEvents.contains { if case .ropeCast(0, .car(1), _, _) = $0 { return true }; return false })
        var wide = chase(across: radius)
        wide.step(input: press, rivalInputs: [.idle(tick: 0)])
        #expect(wide.state.ropes.isEmpty)
    }

    @Test("Further out the beam is a narrow cone: inside 2.5 degrees is held, 7 is a miss")
    func beamIsANarrowCone() {
        let degree = Double.pi / 180
        var inside = chase(gap: 1.0, across: 1.0 * tan(2.5 * degree))
        inside.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(inside.state.ropes.first?.target == .car(1))
        var outside = chase(gap: 1.0, across: 1.0 * tan(7 * degree))
        outside.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(outside.state.ropes.isEmpty)
    }

    @Test("A held beam sweeps: a ship that drifts into the cone is caught without a fresh press")
    func beamSweepsWhileHeld() {
        var race = chase(gap: 1.0, across: TrackConfiguration().shipRadius * 4, speed: 0)
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty)
        race.state.cars[1].position = race.state.cars[0].position + SIMD2(cos(race.state.cars[0].heading), sin(race.state.cars[0].heading)) * 1.0
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.target == .car(1))
    }

    @Test("A miss is three hulls off the line close in, and still costs the switch-on")
    func ropeIsThin() {
        var race = chase(across: TrackConfiguration().shipRadius * 3)
        let speed = race.state.cars[0].speed
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty)
        #expect(race.lastEvents.contains { if case .ropeCast(0, nil, _, _) = $0 { return true }; return false })
        #expect(abs(speed - race.state.cars[0].speed - race.configuration.ropeRecoil) < 1e-9)
        for _ in 0..<Int(race.configuration.refireSeconds / race.configuration.stepDuration) + 2 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
            #expect(!race.lastEvents.contains { if case .ropeCast(car: 0, target: _, from: _, to: _) = $0 { return true }; return false })
        }
        race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.lastEvents.contains { if case .ropeCast(car: 0, target: _, from: _, to: _) = $0 { return true }; return false })
    }

    @Test("A rope that catches takes from the target exactly what it gives the owner")
    func ropeDrains() {
        // Slow enough that the owner stays under cruise, where nothing drags.
        var race = chase(speed: 0.8)
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes == [Rope(owner: 0, target: .car(1), ticksLeft: race.state.ropes.first?.ticksLeft ?? 0)])
        let before = momentum(race)
        let owner = race.state.cars[0].speed
        let target = race.state.cars[1].speed
        for _ in 0 ..< 30 { race.step(input: held, rivalInputs: [.idle(tick: 0)]) }
        #expect(simd_distance(momentum(race), before) < 1e-9)
        #expect(race.state.cars[0].speed > owner + 0.3)
        #expect(race.state.cars[1].speed < target - 0.3)
    }

    @Test("A held beam lets go once the pair have closed up, without whipping the holder")
    func ropeLetsGo() {
        var race = chase(gap: 1.2, speed: 0)
        race.configuration.shipRopeSeconds = 8
        race.configuration.ropePull = 0.6
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.owner == 0)
        var snappedClean = false
        for _ in 0 ..< 600 {
            race.step(input: held, rivalInputs: [.idle(tick: 0)])
            if race.lastEvents.contains(.ropeSnapped(car: 0, target: .car(1))) {
                snappedClean = race.state.ropes.isEmpty && race.state.cars[0].spin == 0 && race.state.cars[0].damage == 0
                break
            }
        }
        #expect(snappedClean)
    }

    @Test("Letting go inside the safe window drops the line clean")
    func earlyReleaseIsClean() {
        var race = chase(gap: 1.2, speed: 0)
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty)
        #expect(race.state.cars[0].spin == 0)
        #expect(race.state.cars[0].stunSeconds == 0)
        #expect(race.state.cars[0].damage == 0)
    }

    @Test("Holding a ship to the cap snaps harder than letting go in the loaded window")
    func overholdSnapsHarderThanALateRelease() {
        func spin(releaseAfter: Double?) -> Double {
            var race = chase(gap: 1.4, speed: 0)
            let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
            race.step(input: held, rivalInputs: [.idle(tick: 0)])
            let caught = race.state.elapsed
            while !race.state.ropes.isEmpty, race.state.elapsed - caught < (releaseAfter ?? 100) {
                race.step(input: held, rivalInputs: [.idle(tick: 0)])
            }
            if releaseAfter != nil, !race.state.ropes.isEmpty {
                race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
            }
            #expect(race.state.ropes.isEmpty)
            #expect(race.state.cars[0].stunSeconds > 0)
            #expect(race.state.cars[0].damage > 0)
            return abs(race.state.cars[0].spin)
        }
        let late = spin(releaseAfter: 0.55)
        let capped = spin(releaseAfter: nil)
        #expect(late > 2, "a late release barely whipped: \(late)")
        #expect(capped > late, "riding the cap (\(capped)) should out-spin a midway release (\(late))")
    }

    @Test("Caught on a beam, the bolt pad zaps the holder: the hold snaps, no bolt flies, the holder floods")
    func beamTargetZapsTheHolder() {
        var race = chase(speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.target == .car(1))
        var zap = PlayerInput.idle(tick: 0)
        zap.fire = true
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true, rope: true), rivalInputs: [zap])
        #expect(race.state.ropes.isEmpty)
        #expect(race.state.bolts.isEmpty, "a counter is not a shot")
        #expect(race.lastEvents.contains { if case .countered(car: 1, holder: 0, zap: true, _, _) = $0 { return true }; return false })
        // Flooded: the gas does nothing until the engine catches on its own.
        let gas = PlayerInput(tick: 0, torque: 0, thrust: true)
        var relitAt: Double?
        let zappedAt = race.state.elapsed
        for _ in 0 ..< Int((race.configuration.zapRelightSeconds + 0.5) / race.configuration.stepDuration) {
            race.step(input: gas, rivalInputs: [.idle(tick: 0)])
            if race.lastEvents.contains(.relit(car: 0)) { relitAt = race.state.elapsed }
            if relitAt == nil { #expect(!race.state.cars[0].thrusting) }
        }
        let out = (relitAt ?? 99) - zappedAt
        #expect(abs(out - race.configuration.zapRelightSeconds) < 0.02, "relit after \(out) s")
        #expect(race.state.cars[0].thrusting)
    }

    @Test("A zapped holder that pumps the gas relights after zapStallSeconds")
    func zappedHolderPumpsBack() {
        var race = chase(speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        var zap = PlayerInput.idle(tick: 0)
        zap.fire = true
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [zap])
        let zappedAt = race.state.elapsed
        var relitAt: Double?
        for tick in 0 ..< 240 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: tick % 8 < 4), rivalInputs: [.idle(tick: 0)])
            if race.lastEvents.contains(.relit(car: 0)) { relitAt = race.state.elapsed; break }
        }
        let out = (relitAt ?? 99) - zappedAt
        #expect(out >= race.configuration.zapStallSeconds - 1e-9)
        #expect(out < race.configuration.zapRelightSeconds - 0.3, "pumping should beat the auto relight, took \(out) s")
    }

    @Test("Caught on a beam, the beam pad slings the ship free along its own nose")
    func beamTargetSlingsAlongItsNose() {
        var race = chase(speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.target == .car(1))
        // Aim the whip sideways.
        race.state.cars[1].heading += .pi / 2
        var ridden = race
        var sling = PlayerInput.idle(tick: 0)
        sling.rope = true
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        race.step(input: held, rivalInputs: [sling])
        ridden.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty, "the sling snaps the hold and does not cast")
        #expect(race.lastEvents.contains { if case .countered(car: 1, holder: 0, zap: false, _, _) = $0 { return true }; return false })
        let nose = SIMD2(cos(race.state.cars[1].heading), sin(race.state.cars[1].heading))
        let kick = simd_dot(race.state.cars[1].velocity - ridden.state.cars[1].velocity, nose)
        #expect(abs(kick - race.configuration.slingKick) < 0.05, "kick along the nose \(kick)")
        #expect(race.state.cars[1].speed < race.configuration.launchBoostMax)
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty, "a holder still on the pad does not grab the ship straight back")
    }

    @Test("A tap casts at full reach while thrusting; a held pad does not recast")
    func ropeTapCastsAtFullReach() {
        var race = chase(gap: 1.4, speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.lastEvents.contains { if case .ropeCast(0, .car(1), _, _) = $0 { return true }; return false })
        #expect(race.state.cars[0].thrusting)
        #expect(race.state.ropes.first?.owner == 0)
        for _ in 0..<3 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true, rope: true), rivalInputs: [.idle(tick: 0)])
            #expect(!race.lastEvents.contains { if case .ropeCast(car: 0, target: _, from: _, to: _) = $0 { return true }; return false })
        }
    }

    @Test("Letting go of the pad lets go of the catch without cutting thrust")
    func ropeSecondTapReleases() {
        var race = chase(speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.owner == 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true, rope: false), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.isEmpty)
        #expect(race.state.cars[0].thrusting)
        #expect(race.lastEvents.contains { if case .ropeSnapped(car: 0, target: .car(1)) = $0 { return true }; return false })
    }

    @Test("A beam on the rail is one whip per press: capped at ropeSeconds, never re-grabbed while held")
    func beamWallIsOneWhip() {
        var race = chase(gap: 3, speed: 0)
        race.state.cars[0].heading += .pi / 2
        let held = PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        var grabs = 0
        for _ in 0 ..< Int(3.0 / race.configuration.stepDuration) {
            race.step(input: held, rivalInputs: [.idle(tick: 0)])
            grabs += race.lastEvents.filter { if case .ropeCast(0, .wall, _, _) = $0 { return true }; return false }.count
        }
        #expect(grabs == 1)
        #expect(race.state.ropes.isEmpty)
        race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        race.state.cars[0].velocity = .zero
        race.state.cars[0].position = Spot(race.track, arc: flatMiddle(race.track) - 1.5).point
        for _ in 0 ..< Int(race.configuration.refireSeconds / race.configuration.stepDuration) + 2 {
            race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        }
        race.step(input: held, rivalInputs: [.idle(tick: 0)])
        #expect(race.lastEvents.contains { if case .ropeCast(0, .wall, _, _) = $0 { return true }; return false },
                "a fresh press grabs the rail again")
    }

    @Test("A wall whip lets go once the anchor is behind the ship's travel")
    func wallWhipLetsGoBehind() {
        let configuration = TrackConfiguration()
        let owner = CarState(position: .zero, heading: 0, velocity: SIMD2(1, 0), sampleIndex: 0)
        let behind = SIMD2(-0.5, 0.3)
        #expect(TrackEngine.wallRopeImpulse(owner: owner, anchor: behind, remainingTicks: 100,
            configuration: configuration, track: stockOval, deformation: RailDeformation(sampleCount: stockOval.samples.count)) == nil)
    }

    @Test("A rope does not reach through a rail")
    func ropeStopsAtTheRail() {
        var race = chase(gap: 3)
        race.state.cars[0].heading += .pi / 2
        let cast = race.castRope(from: 0, charge: 1.0)
        if case .wall = cast.target { } else { Issue.record("Expected to hit a wall") }
        #expect(simd_distance(cast.end, race.state.cars[0].position) < race.configuration.ropeRange - 0.2)
    }

    @Test("The tail may hang out further than the nose before the path follows it")
    func drift() {
        let configuration = TrackConfiguration()
        let slip = (configuration.noseSlip + configuration.tailSlip) / 2
        let sliding = CarState(position: .zero, heading: slip, velocity: SIMD2(1, 0), sampleIndex: 0)
        func travel(_ ship: CarState) -> Double { atan2(ship.velocity.y, ship.velocity.x) }

        // Nose swung into the turn, tail out: inside the allowance, the path holds.
        let tailOut = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: 0, thrust: true), configuration: configuration)
        // Thrust itself adds a nose-directed velocity. Compare with a
        // no-grip burn to isolate the allowance from that acceleration.
        var noGrip = configuration
        noGrip.driftGrip = 0
        let thrustOnly = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: 0, thrust: true), configuration: noGrip)
        #expect(abs(travel(tailOut) - travel(thrustOnly)) < 1e-12)

        // Steering back against the same slide, the nose's allowance is tighter:
        // the path is dragged round towards it, speed kept.
        let noseOut = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: true), configuration: configuration)
        #expect(travel(noseOut) > 1e-3)

        // No grip is pure ice.
        var ice = configuration
        ice.driftGrip = 0
        #expect(abs(travel(TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: false), configuration: ice))) < 1e-12)
    }

    @Test("Riding a rail draws the nose round with it")
    func railTurnsTheNose() {
        var race = engine(flatTrack)
        let track = race.track
        let arc = flatMiddle(track)
        let limit = track.halfWidth(.right, index: track.sampleIndex(atArcLength: arc)) - race.configuration.shipRadius
        let spot = Spot(track, arc: arc, offset: -(limit - 0.002))
        let along = atan2(spot.tangent.y, spot.tangent.x)
        // Burning with the nose 20 degrees into the right rail.
        let start = 0.35
        race.place(0, at: spot.point, velocity: spot.tangent * 1.5 - spot.normal * 0.2, heading: along - start)
        let burn = PlayerInput(tick: 0, torque: 0, thrust: true)
        var contact = 0
        for _ in 0 ..< 120 {
            race.step(input: burn)
            if race.state.player.railContact { contact += 1 }
        }
        let off = race.state.player.heading - along
        let error = abs(atan2(sin(off), cos(off)))
        print("rail nose: start \(start) end \(error) contact \(contact)/120")
        #expect(error < start / 2, "rail never turned the nose: \(error)")
        #expect(race.state.player.damage == 0)
    }

    @Test("A piece can start narrow and finish wide")
    func taperedPiece() {
        let track = TrackGeometry(blueprint: TrackBlueprint(id: "taper", name: "Taper", blurb: "", pieces: [
            .straight(4, 0.2, to: 0.45), .left(1.25, 90, 0.45), .flex(0.45), .left(1.25, 90, 0.45),
            .flex(0.45), .left(1.25, 90, 0.45), .straight(0.3, 0.45), .left(1.25, 90, 0.45),
        ]))
        func width(at arc: Double) -> Double {
            track.leftWidth[track.samples.firstIndex { $0.arcLength >= arc } ?? 0]
        }
        #expect(width(at: 0.5) < 0.23, "start is not narrow: \(width(at: 0.5))")
        #expect(width(at: 2.0) > 0.25 && width(at: 2.0) < 0.4, "middle does not taper: \(width(at: 2.0))")
        #expect(width(at: 3.6) > 0.42, "end is not wide: \(width(at: 3.6))")
    }

    @Test("A ship on the bridge and one underneath pass through each other", arguments: ["crossover", "lasso"])
    func bridgeCrossing(id: String) {
        var race = engine(id, rivals: 1)
        let track = race.track
        var crossing: (ground: Int, deck: Int)?
        search: for i in track.samples.indices where track.height[i] == 0 {
            for j in track.samples.indices where track.height[j] == 1 {
                if simd_distance(track.samples[i].point, track.samples[j].point) < 0.02 {
                    crossing = (i, j)
                    break search
                }
            }
        }
        guard let crossing else {
            Issue.record("no crossing")
            return
        }
        let ground = track.samples[crossing.ground]
        let deck = track.samples[crossing.deck]
        race.place(0, at: ground.point, velocity: ground.tangent * 1.2)
        race.state.cars[0].sampleIndex = crossing.ground
        race.place(1, at: deck.point, velocity: deck.tangent * 1.2)
        race.state.cars[1].sampleIndex = crossing.deck
        var touched = false
        for _ in 0 ..< 30 {
            race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false))
            if race.lastEvents.contains(where: { if case .shipContact = $0 { return true }; return false }) { touched = true }
            #expect(track.isRaised(race.state.cars[1].sampleIndex), "deck ship fell through")
            #expect(!track.isRaised(race.state.cars[0].sampleIndex), "ground ship jumped up")
        }
        #expect(!touched)
        #expect(race.state.cars[0].damage == 0 && race.state.cars[1].damage == 0)
    }

    @Test("Two hulls meeting bounce apart, both take damage, and it reports once")
    func shipContact() {
        var race = engine(flatTrack, rivals: 1)
        let track = race.track
        let middle = flatMiddle(track)
        let back = Spot(track, arc: middle - 0.2)
        let front = Spot(track, arc: middle + 0.2)
        race.place(0, at: back.point, velocity: back.tangent * 0.8)
        race.place(1, at: front.point, velocity: -front.tangent * 0.8)
        var contacts = 0
        for _ in 0 ..< 40 {
            race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
            contacts += race.lastEvents.filter {
                if case .shipContact = $0 { return true }
                return false
            }.count
        }
        #expect(contacts == 1)
        let first = race.state.cars[0]
        let second = race.state.cars[1]
        #expect(first.damage > 0.2 && second.damage > 0.2)
        #expect(simd_dot(second.position - first.position, second.velocity - first.velocity) > 0)
        #expect(abs(first.speed - 0.8 * race.configuration.shipRestitution) < 0.02)
    }

    @Test("The same inputs fly the same race")
    func deterministic() {
        func fly() -> TrackState {
            var race = engine("wedge", rivals: 3)
            for tick in 0 ..< 3000 {
                let input = PlayerInput(
                    tick: UInt64(tick),
                    torque: sin(Double(tick) * 0.013),
                    thrust: tick % 90 < 60,
                    fire: false,
                    tractor: tick % 400 > 380
                )
                race.step(input: input)
            }
            return race.state
        }
        #expect(fly() == fly())
    }
}

// MARK: - Racing

@Suite("Racing")
struct TrackRaceTests {
    @Test("A full field of pace ships gets round every track and takes the flag", arguments: trackIDs)
    func fieldFinishes(id: String) {
        // Race the shipped handling defaults rather than the harsher raw
        // physics-lab configuration used by the contact tests above.
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = id
        tuning.rivalCount = 3
        // This test requires every ship to finish; crash eliminations have
        // their own tests and intentionally produce a DNF. Hull wear still
        // counts up (printed below) but never wrecks: on auto laps, Shark
        // Bait and DaClaww wear bots to 100% in five laps.
        tuning.crashOutMode = false
        tuning.wreckAtFullDamage = false
        var race = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps)
        var railStrikes = [Int](repeating: 0, count: 4)
        var worstWindowMiss = 0.0
        while race.state.finishOrder.count < 4, race.state.elapsed < 240 {
            var traffic = race.state.cars
            traffic.removeFirst()
            let input = TrackEngine.paceCommand(
                track: race.track,
                car: race.state.player,
                configuration: race.configuration,
                pace: race.configuration.rivalPace,
                traffic: traffic,
                tick: race.state.tick
            )
            let previous = race.state.player.sampleIndex
            race.step(input: input)
            for hit in strikes(race.lastEvents) { railStrikes[hit.car] += 1 }

            let position = race.state.player.position
            let windowed = race.track.placement(of: position, near: previous)
            // Under a bridge the deck is nearer; only its own level counts.
            let level = race.track.hasBridges ? race.track.tier(windowed.sampleIndex) : nil
            let full = race.track.nearest(to: position, from: 0, through: race.track.samples.count - 1, level: level)
            var drift = abs(full.sampleIndex - previous)
            drift = min(drift, race.track.samples.count - drift)
            // On close parallel stretches (the reshaped Claw), the global
            // nearest point can be on another part of the lap. Placement
            // deliberately stays on the current stretch, as the dedicated
            // windowed-placement test requires.
            if drift <= TrackGeometry.placementWindow {
                worstWindowMiss = max(worstWindowMiss, simd_distance(windowed.closest, position) - simd_distance(full.closest, position))
            }
        }
        let cars = race.state.cars
        let times = cars.map { $0.finishSeconds.map { String(format: "%.1f", $0) } ?? "DNF" }
        let bests = cars.map { $0.bestLapSeconds.map { String(format: "%.1f", $0) } ?? "-" }
        let damage = cars.map { String(format: "%.2f", $0.damage) }
        print("field \(id): finish \(times) best \(bests) strikes \(railStrikes) damage \(damage) dent \(String(format: "%.3f", race.state.deformation.deepest))")
        #expect(race.state.finishOrder.count == 4, "\(id): not everyone finished")
        #expect(worstWindowMiss < 0.02, "\(id): windowed placement lost the ship by \(worstWindowMiss)")
        #expect(race.state.phase == .finished)
        #expect(Set(race.state.standings) == Set(0 ..< 4))
    }

    /// Holding the gas and steering at the middle of the road ahead: the
    /// least a player does. Pace ships used to lose to it by a fifth.
    @Test("A pace ship at the default pace beats a ship that just holds the gas", arguments: trackIDs)
    func paceBeatsGas(id: String) {
        // Not on a track with Supercross jumps: they are sized for the stock
        // race tuning, and this bare configuration's ship is thrown about by
        // them (Whoop Yard 46.6 s against 34.0). On the stock tuning a pace
        // ship laps within 1-4% of build 234 on all three (sim 160).
        guard !TrackCatalog.track(id: id).hasSupercrossMounds else { return }
        func finish(_ fly: (TrackEngine) -> PlayerInput) -> Double {
            var race = engine(id)
            while race.state.finishOrder.isEmpty, race.state.elapsed < 240 {
                race.step(input: fly(race))
            }
            return race.state.player.finishSeconds ?? .infinity
        }
        let pace = finish { race in
            TrackEngine.paceCommand(track: race.track, car: race.state.player, configuration: race.configuration, pace: race.configuration.rivalPace, tick: race.state.tick)
        }
        let gas = finish { race in
            let car = race.state.player
            let here = race.track.placement(of: car.position, near: car.sampleIndex)
            let target = race.track.samples[race.track.index(from: here.sampleIndex, advancing: 0.35)].point
            var error = atan2(target.y - car.position.y, target.x - car.position.x) - car.heading
            error = atan2(sin(error), cos(error))
            return PlayerInput(tick: race.state.tick, torque: error > 0.08 ? 1 : (error < -0.08 ? -1 : 0), thrust: true, fire: false, tractor: false)
        }
        print("pace vs gas \(id): \(String(format: "%.1f / %.1f", pace, gas))")
        // The pace planner doesn't read gravity slopes, so on a sloped
        // track it only has to win.
        // Whoop Yard lost its kickers (sim 132), which had cost the ship that
        // only holds the gas more than they cost the planner.
        let margin = id == "whoopyard" ? 0.97 : TrackCatalog.blueprint(id: id).map { $0.slopes.isEmpty } ?? true ? 0.95 : 0.98
        #expect(pace < gas * margin, "\(id): pace ship \(pace)s, holding the gas \(gas)s")
    }
}

// MARK: - Tuning

@Suite("Tuning")
struct TrackTuningTests {
    @Test("Settings survive a relaunch and an unknown track falls back")
    @MainActor
    func persists() throws {
        let suite = "warble.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrackTuningStore(defaults: defaults)
        store.trackID = "claw"
        store.laps = 5
        store.bendPerHit = 0.02
        store.hullDamage = false
        #expect(store.snapshot.configuration.damagePerHit == 0, "hull damage off costs nothing")
        store.hullDamage = true
        store.turnRate = 8
        let reopened = TrackTuningStore(defaults: defaults)
        #expect(reopened.snapshot == store.snapshot)
        #expect(reopened.snapshot.configuration.bendPerHit == 0.02)
        #expect(reopened.snapshot.configuration.damagePerHit == store.damagePerHit)
        #expect(reopened.snapshot.configuration.torqueRate == 8)
        #expect(reopened.snapshot.track.id == "claw")
        reopened.reset()
        #expect(reopened.trackID == "claw")
        #expect(reopened.laps == TrackTuningSnapshot.defaults.laps)

        defaults.set("gone", forKey: "warble.trackID")
        #expect(TrackTuningStore(defaults: defaults).trackID == TrackCatalog.defaultID)
        #expect(Set(trackIDs).count == trackIDs.count)
    }

    @Test("New races start at two laps and a rival pace of three")
    func newRaceDefaults() {
        let defaults = TrackTuningSnapshot.defaults
        #expect(defaults.laps == 2)
        #expect(defaults.rivalPace == 3)
        #expect(defaults.shipScale == 1.3)
        #expect(defaults.terminalSpeed == 0.5)
        #expect(defaults.turnRate == 4.0)
        #expect(defaults.friction == 0.5)
        #expect(defaults.glanceAngle == 55)
        #expect(defaults.headOnSpeedKept == 0.5)
        #expect(defaults.bendPerHit == 0.15)
        #expect(defaults.glanceBounce == 0.01)
        #expect(defaults.headOnBounce == 0.05)
        #expect(defaults.bermGrab == 0.2)
        #expect(defaults.bermDrive == 0.22)
        #expect(defaults.bermHold == 0.1)
        #expect(defaults.railHold == 0.2)
        #expect(defaults.railScrape == 0.5)
        #expect(defaults.crashOutWallSpeed == 4.2)
        #expect(defaults.crashOutShipSpeed == 7.0)
        #expect(defaults.hullDamage && defaults.wreckAtFullDamage)
        #expect(defaults.damagePerHit == 0.02)
        #expect(defaults.powerAtWreck == 0.5)
    }

    @Test("Terminal speed defaults to half and clamps to the race-tuning range")
    func terminalSpeedDefaultAndClamp() {
        #expect(TrackTuningSnapshot.defaultTerminalSpeed == 0.5)
        #expect(TrackTuningSnapshot.defaults.terminalSpeed == 0.5)
        #expect(TrackTuningSnapshot.defaults.configuration.terminalSpeed == 0.5)
        #expect(TrackTuningSnapshot.terminalSpeedRange == 0.1 ... 3.0)
        #expect(TrackTuningSnapshot.clampedTerminalSpeed(0.05) == 0.1)
        #expect(TrackTuningSnapshot.clampedTerminalSpeed(3.5) == 3.0)
        #expect(TrackTuningSnapshot.clampedTerminalSpeed(0.5) == 0.5)
        #expect(TrackTuningSnapshot.clampedTerminalSpeed(.nan) == 0.5)
        #expect(TrackTuningSnapshot.clampedTerminalSpeed(.infinity) == 0.5)
        var snap = TrackTuningSnapshot.defaults
        snap.terminalSpeed = 0
        #expect(snap.configuration.terminalSpeed == 0.1)
        snap.terminalSpeed = 4
        #expect(snap.configuration.terminalSpeed == 3.0)
    }

    @Test("A saved terminal speed from before the 0.5 default is not kept")
    @MainActor
    func terminalSpeedKeyBumpIgnoresTheOldDefault() throws {
        let suite = "warble.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1.0, forKey: "warble.terminalSpeed4")
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.terminalSpeed == 0.5)

        store.terminalSpeed = 0.2
        let reopened = TrackTuningStore(defaults: defaults)
        #expect(reopened.terminalSpeed == 0.2)

        defaults.set(0.01, forKey: "warble.terminalSpeed5")
        #expect(TrackTuningStore(defaults: defaults).terminalSpeed == 0.1)
        defaults.set(4.0, forKey: "warble.terminalSpeed5")
        #expect(TrackTuningStore(defaults: defaults).terminalSpeed == 3.0)
    }
}


struct BermTests {
    /// A ship glancing into the first berm on iansmaze, or into the same
    /// rail with every berm scraped off.
    private func ride(bank: Bool, noseFirst: Bool = false, steps: Int = 1) -> (TrackEngine, Double, Double) {
        var blueprint = TrackCatalog.blueprint(id: "iansmaze")!.migratingPieceBerms()
        let stretch = blueprint.berms[0]
        if !bank { blueprint.berms = [] }
        let track = TrackGeometry(blueprint: blueprint)
        var config = TrackConfiguration()
        config.rivalCount = 0
        var race = TrackEngine(track: track, configuration: config, laps: 2)
        let start = track.arcLength(of: stretch.from)!
        var end = track.arcLength(of: stretch.to)!
        if end <= start { end += track.totalLength }
        let i = track.sampleIndex(atArcLength: start + (end - start) * 0.35)
        let sample = track.samples[i]
        let side = stretch.side
        let sign = side.sign
        let position = track.railPoint(side, index: i) - sample.normal * (sign * (config.shipRadius - 0.001))
        let placement = track.placement(of: position, near: i)
        let outward = track.railOutward(side, at: placement)
        let tangent = SIMD2(-outward.y * sign, outward.x * sign)
        let forwardTangent = simd_dot(tangent, sample.tangent) >= 0 ? tangent : -tangent
        let velocity = noseFirst ? outward * 1.2 : forwardTangent * 1.0 + outward * 0.2
        let heading = atan2(velocity.y, velocity.x)
        race.place(0, at: position, velocity: velocity, heading: heading)
        for step in 0 ..< steps {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            if step > 0 && !race.state.player.railContact { break }
        }
        let exitPlacement = track.placement(of: race.state.player.position, near: race.state.player.sampleIndex)
        let exitOutward = track.railOutward(side, at: exitPlacement)
        let exitTangent = SIMD2(-exitOutward.y * sign, exitOutward.x * sign)
        let forwardExitTangent = simd_dot(exitTangent, sample.tangent) >= 0 ? exitTangent : -exitTangent
        return (race, simd_dot(race.state.player.velocity, forwardExitTangent), abs(race.state.player.heading - heading))
    }

    @Test("A shallow berm ride gains along-rail speed and leaves the nose alone; a plain rail pulls it round")
    func carriesAndTurns() {
        let (bank, exit, turn) = ride(bank: true)
        let (_, plainExit, plainTurn) = ride(bank: false)
        print("berm ride: entry along 1.000, exit \(exit), plain exit \(plainExit), heading delta \(turn) rad vs plain \(plainTurn) rad")
        #expect(exit > 1)
        #expect(exit > plainExit)
        #expect(turn < 1e-9)
        #expect(plainTurn > turn)
        #expect(bank.state.player.damage == 0)
        #expect(bank.state.deformation.deepest == 0)
        let (released, releasedAlong, releasedTurn) = ride(bank: true, steps: 240)
        let (_, _, plainReleasedTurn) = ride(bank: false, steps: 240)
        print("berm release: entry along 1.000, exit along \(releasedAlong), heading delta \(releasedTurn) rad vs plain \(plainReleasedTurn) rad")
        #expect(releasedAlong > 1)
        #expect(releasedTurn < plainReleasedTurn)
        #expect(!released.state.player.railContact)
        #expect(released.state.player.damage == 0)
        #expect(released.state.deformation.deepest == 0)
    }

    @Test("Nose first into a Gravity Berm is a jump, not a crash, and leaves the rail straight")
    func squareHit() {
        let (bank, _, _) = ride(bank: true, noseFirst: true)
        let (plain, _, _) = ride(bank: false, noseFirst: true)
        #expect(bank.state.player.damage == 0)
        #expect(plain.state.player.damage > 0)
        // The berm cushions the dive (wire v79), so it lands softer, not harder.
        #expect(bank.state.player.damage < plain.state.player.damage)
        #expect(bank.state.deformation.deepest == 0)
        #expect(bank.state.deformation.revision == 0)
    }

    @Test("Repeated berm grinding cannot compound past the speed cap")
    func grindingIsBounded() {
        var (race, _, _) = ride(bank: true)
        let track = race.track
        let i = (track.bermRight.firstIndex(where: { $0 > 0.9 }) ?? track.bermLeft.firstIndex(where: { $0 > 0.9 }))!
        let side: RailSide = track.berm(.right, at: i) > 0 ? .right : .left
        let sign = side.sign
        let sample = track.samples[i]
        let position = track.railPoint(side, index: i) - sample.normal * (sign * (race.configuration.shipRadius - 0.001))
        let placement = track.placement(of: position, near: i)
        let outward = track.railOutward(side, at: placement)
        let tangent = SIMD2(-outward.y * sign, outward.x * sign)
        let forwardTangent = simd_dot(tangent, sample.tangent) >= 0 ? tangent : -tangent
        let cap = race.configuration.terminalSpeed * (1 + race.configuration.bermSpeedCap)
        var peak = 0.0
        for _ in 0 ..< 1200 {
            // Keep grinding the same bank, preserving every previous gain.
            let speed = race.state.player.speed
            race.place(0, at: position, velocity: forwardTangent * speed + outward * 0.1)
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true))
            peak = max(peak, race.state.player.speed)
            #expect(race.state.player.speed <= cap + 1e-10)
        }
        #expect(peak > race.configuration.terminalSpeed)
        #expect(race.state.player.damage == 0)
        #expect(race.state.deformation.deepest == 0)
    }

    @Test("A berm holds on the outside rail of corner sequences and leaves the rail where it is")
    func outsideBank() {
        let blueprint = TrackCatalog.blueprint(id: "iansmaze")!.migratingPieceBerms()
        let track = TrackGeometry(blueprint: blueprint)
        var plain = blueprint
        plain.berms = []
        let unbanked = TrackGeometry(blueprint: plain)
        #expect(!blueprint.berms.isEmpty)
        #expect(Set(blueprint.berms.map(\.side)).count == 2)
        for stretch in blueprint.berms {
            // The middle of each painted berm: on a corner's outside rail,
            // holding, and neither rail moved -- the berm's line is the rail's.
            let start = track.arcLength(of: stretch.from)!
            var end = track.arcLength(of: stretch.to)!
            if end <= start { end += track.totalLength }
            let i = track.sampleIndex(atArcLength: (start + end) / 2)
            let other: RailSide = stretch.side == .left ? .right : .left
            #expect(track.curvature[i] * stretch.side.sign < 0, "berm on the inside of a bend at \(i)")
            #expect(abs(unbanked.halfWidth(stretch.side, index: i) - track.halfWidth(stretch.side, index: i)) < 1e-9)
            #expect(track.berm(stretch.side, at: i) == 1)
            #expect(track.berm(other, at: i) == 0)
            #expect(abs(unbanked.halfWidth(other, index: i) - track.halfWidth(other, index: i)) < 1e-9)
        }
        for side in RailSide.allCases {
            let bank = TrackBlueprint.Warble.berm(side: side, depth: 0.08)
            for u in [0.0, 0.5, 1.0] {
                let kick = TrackGeometry.kick(bank, at: u, along: 1)
                #expect(kick.left == 0 && kick.right == 0)
            }
        }
    }
}

@Suite("Gravity ruts and lines")
struct GravityRutTests {
    @Test("Depositing wear deepens the rut and records revision")
    func depositWear() {
        var map = TrackRutMap(sampleCount: 100)
        #expect(map.wear(at: 10, bin: TrackRutMap.centerBin) == 0)
        #expect(map.revision == 0)

        map.deposit(around: 10, normalizedOffset: 0, amount: 0.1)
        #expect(map.wear(at: 10, bin: TrackRutMap.centerBin) > 0)
        #expect(map.revision > 0)

        let channel = map.rutChannel(at: 10, normalizedOffset: 0.05)
        #expect(channel != nil)
        #expect(abs(channel!.centerOffset) < 0.15)
        #expect(channel!.wear > 0.05)
    }

    @Test("A rut is wide enough to hold a hull")
    func aRutHoldsAHull() {
        var map = TrackRutMap(sampleCount: 100)
        map.deposit(around: 10, normalizedOffset: 0, amount: 0.5, radius: 3)
        for bin in TrackRutMap.centerBin - 3 ... TrackRutMap.centerBin + 3 {
            #expect(map.wear(at: 10, bin: bin) > 0.05)
        }
        #expect(map.lanes(at: 10).count == 1)
    }

    @Test("A line flown beside a rut moulds it over instead of cutting a second lane")
    func ruttedTarmacIsMouldable() {
        var map = TrackRutMap(sampleCount: 100)
        for _ in 0 ..< 40 { map.deposit(around: 10, normalizedOffset: 0, amount: 0.02) }
        #expect(abs(map.lanes(at: 10)[0].centerOffset) < 0.01)

        // The field moves its line a third of a half-width to the left.
        for _ in 0 ..< 80 { map.deposit(around: 10, normalizedOffset: 0.35, amount: 0.02) }
        let lanes = map.lanes(at: 10)
        #expect(lanes.count == 1)
        #expect(abs(lanes[0].centerOffset - 0.35) < 0.1)
    }

    @Test("Lines a road apart stand as two ruts, not more")
    func farLinesKeepTheirOwnRuts() {
        var map = TrackRutMap(sampleCount: 100)
        for _ in 0 ..< 40 {
            for u in [-0.8, -0.7, 0.7, 0.8] { map.deposit(around: 10, normalizedOffset: u, amount: 0.02) }
        }
        #expect(map.lanes(at: 10).count == 2)
    }

    @Test("A race leaves the tarmac uncut")
    func shipsCarveRuts() {
        let track = TrackCatalog.track(id: "iansmaze")
        var engine = TrackEngine(track: track, laps: 1, pilots: 1)
        // Advance past countdown
        while engine.state.phase == .countdown {
            engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: true))
        }
        #expect(engine.state.phase == .racing)

        // Step 120 ticks (1 second) of racing
        for _ in 0 ..< 120 {
            engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: true))
        }

        #expect(engine.state.rutMap.revision == 0)
        #expect(engine.state.rutMap.wear.allSatisfy { $0 == 0 })
    }

    @Test("Low friction allows zero-gravity coasting with near-zero deceleration")
    func zeroGravityCoasting() {
        var config = TrackConfiguration()
        config.dragRate = 0.35
        let initialSpeed = 1.6
        var ship = CarState(position: .zero, heading: 0, velocity: SIMD2(initialSpeed, 0), sampleIndex: 0)
        // Coast for 240 ticks (2 seconds)
        for _ in 0 ..< 240 {
            ship = TrackEngine.fly(ship, control: .idle(tick: 0), configuration: config)
        }
        // Speed drops less than 2% over 2 full seconds of zero-gravity coasting
        #expect(ship.speed > initialSpeed * 0.98)
    }

    /// A ship a little off the middle of a worn rut, one step on.
    private func steppedInRut(headingOffset: Double) -> (before: CarState, after: CarState) {
        let track = TrackCatalog.track(id: "iansmaze")
        var engine = TrackEngine(track: track, laps: 1, pilots: 1)
        for sample in 10 ... 40 {
            for _ in 0 ..< 5 { engine.state.rutMap.deposit(around: sample, normalizedOffset: 0.0, amount: 0.8) }
        }
        while engine.state.phase == .countdown {
            engine.step(input: .idle(tick: engine.state.tick))
        }
        let spot = Spot(track, arc: track.samples[20].arcLength, offset: 0.03)
        engine.place(0, at: spot.point, velocity: spot.tangent * (engine.configuration.terminalSpeed * 0.95))
        engine.state.cars[0].heading += headingOffset
        let before = engine.state.player
        engine.step(input: .idle(tick: engine.state.tick))
        return (before, engine.state.player)
    }

    @Test("A painted rut does not grab the ship")
    func aRutIsFeltNotForced() {
        let (before, after) = steppedInRut(headingOffset: 0)
        #expect(!after.inRut)
        #expect(after.rutWobbleTicks == 0)
        #expect(after.heading == before.heading)
    }

    @Test("Pointing the nose across a rut lets the ship out")
    func noseAcrossLeavesTheRut() {
        #expect(!steppedInRut(headingOffset: 0.8).after.inRut)
    }

    @Test("Cyan center berm is shorter than outer rail berm, concentrated around corner apex")
    func shorterCyanCenterBerm() {
        let track = TrackCatalog.track(id: "iansmaze")
        let totalCenterBermCount = track.centerBerm.filter { $0 > 0.05 }.count
        let totalOuterBermCount = (0 ..< track.samples.count).filter {
            track.bermLeft[$0] > 0.05 || track.bermRight[$0] > 0.05
        }.count
        #expect(totalCenterBermCount > 0)
        #expect(totalCenterBermCount < totalOuterBermCount)
    }
}

struct SettleTests {
    @Test("A pilot wrecked in the lead is passed by the field that races on")
    func wreckedLeaderTakesWhatIsLeft() {
        var engine = CloseRacingFixtures.engine(rivals: 3)
        // The pilot sits on the grid while the rivals get going: flown
        // straight off a launch boost they would wreck on the first bend.
        // Crash Out waits until they are clear: on the four-wide grid a rival
        // launching from the row behind can ram the parked pilot.
        let crashOut = engine.configuration.crashOutEnabled
        engine.configuration.crashOutEnabled = false
        for _ in 0 ..< 1500 { engine.step(inputs: [0: .idle(tick: engine.state.tick)]) }
        engine.configuration.crashOutEnabled = crashOut
        #expect(engine.state.phase == .racing)
        // Park the pilot a nose ahead of every rival, then wreck them there.
        let lead = engine.state.cars.dropFirst().map(\.lapProgress).max()! + 0.02
        CloseRacingFixtures.place(&engine, car: 0, arc: lead * engine.track.totalLength)
        engine.state.cars[0].wrecked = true
        engine.state.phase = .finished
        #expect(engine.state.place(of: 0) == 1)
        #expect(!engine.isSettled)

        let began = Date()
        let from = engine.state.tick
        let produced = engine.runToFinish(maxTicks: 120 * 240)
        let seconds = Date().timeIntervalSince(began)
        print("SETTLE ticks=\(engine.state.tick - from) wall=\(seconds)s")
        #expect(engine.isSettled, "field never got in: \(engine.state.finishOrder)")
        #expect(engine.state.finishOrder.count == 3)
        #expect(!produced.isEmpty)
        #expect(engine.state.place(of: 0) == 4)
        // Done means done: another pass steps nothing.
        let tick = engine.state.tick
        engine.runToFinish(maxTicks: 100)
        #expect(engine.state.tick == tick)
    }
}

struct AutoLapsTests {
    @Test("Auto laps race about the same distance: seven on Oval, two on the long tracks")
    func autoLapsFollowTheTrack() {
        func laps(_ id: String) -> Int {
            var tuning = TrackTuningSnapshot.defaults
            tuning.trackID = id
            tuning.laps = TrackTuningSnapshot.autoLaps
            return tuning.racedLaps
        }
        // Two thirds of the old distance (Ian 2026-12-21: ten laps took forever).
        #expect(laps("oval") == 7)
        #expect(laps("wedge") == 6)
        #expect(laps("lasso") == 4)
        // 2026-12-28: the skinny tracks were scaled up, so their laps are longer.
        #expect(laps("wetzel") == 3)
        #expect(laps("floopfinity") == 2)
        #expect(laps("bozo") == 2)
        for id in ["serpent", "omega", "warble", "itzakadoozie"] { #expect(laps(id) == 2, "\(id)") }
        // Halfway between counts takes the extra lap.
        #expect(TrackCatalog.laps(forLength: TrackCatalog.autoLapDistance / 4.5) == 5)
        var picked = TrackTuningSnapshot.defaults
        picked.trackID = "oval"
        picked.laps = 2
        #expect(picked.racedLaps == 2, "a picked count beats auto")
    }
}
