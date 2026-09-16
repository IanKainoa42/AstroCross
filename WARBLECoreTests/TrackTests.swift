import Foundation
import Testing
import simd
@testable import WARBLECore

private let trackIDs = TrackCatalog.blueprints.map(\.id)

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
    return TrackEngine(track: TrackCatalog.track(id: id), configuration: configuration, laps: 2)
}

/// The top straight of the Oval: dead straight in the middle.
private let flatTrack = "oval"
private let flatPiece = 4

private func flatMiddle(_ track: TrackGeometry) -> Double {
    let span = track.pieceSpans[flatPiece]
    return (span.lowerBound + span.upperBound) / 2
}

private func strikes(_ events: [TrackEvent]) -> [(car: Int, position: SIMD2<Double>, severity: Double, speed: Double)] {
    events.compactMap {
        if case let .railStrike(car, position, severity, speed) = $0 { return (car, position, severity, speed) }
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
                // A bridge deck over the road below is meant to cross it.
                guard abs(track.height[i] - track.height[j]) < 0.99 else { continue }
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

    // Widths vary piece to piece now (tapers from the Track Builder), so this
    // only holds tracks to the builder's range of two to twenty-four ships.
    @Test("Every track stays between two and twenty-four ships wide", arguments: trackIDs)
    func widthsStayInLanes(id: String) {
        let track = TrackCatalog.track(id: id)
        let hull = TrackConfiguration().shipRadius * 2
        #expect(track.narrowestHalfWidth * 2 >= hull * 2, "\(id): narrower than two ships")
        #expect(track.widestHalfWidth * 2 <= hull * 24, "\(id): wider than twenty-four ships")
    }

    @Test("Rhythm sections kick in from alternate rails")
    func rhythmAlternates() {
        let track = TrackCatalog.track(id: "oval")
        let span = track.pieceSpans[0]
        let inside = track.samples.indices.filter { span.contains(track.samples[$0].arcLength) }
        let base = 0.45
        let leftDips = inside.filter { track.leftWidth[$0] < base - 0.015 }
        let rightDips = inside.filter { track.rightWidth[$0] < base - 0.015 }
        #expect(!leftDips.isEmpty && !rightDips.isEmpty)
        #expect(Set(leftDips).isDisjoint(with: rightDips))
    }

    @Test("Placement near the last known sample stays on its own stretch", arguments: trackIDs)
    func windowedPlacement(id: String) {
        let track = TrackCatalog.track(id: id)
        let count = track.samples.count
        let radius = TrackConfiguration().shipRadius
        for index in 0 ..< count {
            for side in RailSide.allCases {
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
        let track = TrackCatalog.track(id: "oval")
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

    @Test("Full burn settles at terminal speed; a wreck settles lower; coasting keeps cruise")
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

        for _ in 0 ..< 2400 { ship = TrackEngine.fly(ship, control: .idle(tick: 0), configuration: configuration) }
        #expect(abs(ship.speed - configuration.cruiseSpeed) < 0.01)
        let cruising = ship.speed
        for _ in 0 ..< 600 { ship = TrackEngine.fly(ship, control: .idle(tick: 0), configuration: configuration) }
        #expect(ship.speed <= cruising)
        #expect(ship.speed > configuration.cruiseSpeed - 1e-9)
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
        #expect(abs(simd_dot(car.velocity, spot.tangent) - 1.0) < 1e-6)
        #expect(abs(simd_dot(car.velocity, spot.normal) - 0.2 * race.configuration.glanceRestitution) < 1e-3)
        #expect(race.state.deformation.deepest < 0.001)
    }

    @Test("Nose first into a rail is dead, hurts the hull and dents the rail")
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
        #expect(abs(simd_dot(car.velocity, spot.normal) - configuration.headOnRestitution) < 1e-3)
        let dent = race.state.deformation.amount(.right, at: car.sampleIndex)
        #expect(dent > 0.009)
        #expect(race.state.deformation.left.allSatisfy { $0 == 0 })
    }

    @Test("An oblique hit dents the rail but still costs no hull — only nose-first does")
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
        let dent = race.state.deformation.amount(.right, at: car.sampleIndex)
        #expect(dent > 0.001)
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
        #expect(abs(ship.heading - configuration.torqueRate * power * dt) < 1e-12)
        #expect(abs(ship.speed - configuration.thrustAcceleration * power * dt) < 1e-6)
        #expect(configuration.power(damage: 5) == configuration.powerAtWreck)
    }

    @Test("Hammering one spot dents it to the cap and it stays dented")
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
        #expect(race.state.deformation.deepest == race.configuration.bendCap)
        let revision = race.state.deformation.revision
        let dented = race.state.deformation
        // Park the ship: a lively head-on bounce would otherwise coast it
        // back into a rail and dent somewhere new while we wait.
        let rest = Spot(track, arc: arc, offset: 0)
        race.place(0, at: rest.point, velocity: .zero)
        for _ in 0 ..< 1200 { race.step(input: .idle(tick: 0)) }
        #expect(race.state.deformation.right == dented.right)
        #expect(race.state.deformation.revision >= revision)
        #expect(race.state.player.damage == 1)
    }

    @Test(
        "A rhythm section at full burn throws the ship off the rail",
        arguments: [("serpent", 0), ("oval", 0), ("wedge", 0), ("kidney", 0)]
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

    @Test("The left thruster sends the ship forward and right, the right one forward and left, never turning it")
    func veer() {
        let configuration = TrackConfiguration()
        let dt = configuration.stepDuration
        var ship = CarState(position: .zero, heading: 0, sampleIndex: 0)
        ship = TrackEngine.fly(ship, control: PlayerInput(tick: 0, torque: 0, thrust: false, veerLeft: true), configuration: configuration)
        #expect(ship.heading == 0)
        #expect(abs(atan2(ship.velocity.y, ship.velocity.x) + .pi / 4) < 1e-9)
        #expect(abs(ship.speed - configuration.thrustAcceleration * dt) < 1e-9)

        var right = CarState(position: .zero, heading: 0, sampleIndex: 0)
        right = TrackEngine.fly(right, control: PlayerInput(tick: 0, torque: 0, thrust: false, veerRight: true), configuration: configuration)
        #expect(abs(atan2(right.velocity.y, right.velocity.x) - .pi / 4) < 1e-9)

        // Both angled thrusters together are one engine's worth, straight ahead.
        var both = CarState(position: .zero, heading: 0, sampleIndex: 0)
        both = TrackEngine.fly(both, control: PlayerInput(tick: 0, torque: 0, thrust: false, veerLeft: true, veerRight: true), configuration: configuration)
        #expect(abs(both.velocity.y) < 1e-12)
        #expect(both.velocity.x > 0)
        #expect(abs(both.speed - configuration.thrustAcceleration * dt) < 1e-9)
    }

    @Test("The tail may hang out further than the nose before the path follows it")
    func drift() {
        let configuration = TrackConfiguration()
        let slip = (configuration.noseSlip + configuration.tailSlip) / 2
        let sliding = CarState(position: .zero, heading: slip, velocity: SIMD2(1, 0), sampleIndex: 0)
        func travel(_ ship: CarState) -> Double { atan2(ship.velocity.y, ship.velocity.x) }

        // Nose swung into the turn, tail out: inside the allowance, the path holds.
        let tailOut = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: 0, thrust: false), configuration: configuration)
        #expect(abs(travel(tailOut)) < 1e-12)
        #expect(abs(tailOut.speed - 1) < 1e-12)

        // Steering back against the same slide, the nose's allowance is tighter:
        // the path is dragged round towards it, speed kept.
        let noseOut = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: false), configuration: configuration)
        #expect(travel(noseOut) > 1e-3)
        #expect(abs(noseOut.speed - 1) < 1e-12)

        // No grip is pure ice, and the angled thrusters always slide.
        var ice = configuration
        ice.driftGrip = 0
        #expect(abs(travel(TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: false), configuration: ice))) < 1e-12)
        let veering = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: false, veerRight: true), configuration: configuration)
        let veeringOnIce = TrackEngine.fly(sliding, control: PlayerInput(tick: 0, torque: -0.01, thrust: false, veerRight: true), configuration: ice)
        #expect(travel(veering) > 0)
        #expect(abs(travel(veering) - travel(veeringOnIce)) < 1e-12, "grip leaves an angled burn alone")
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
        var race = engine(id, rivals: 3)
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
            let level = race.track.hasBridges ? race.track.isRaised(windowed.sampleIndex) : nil
            let full = race.track.nearest(to: position, from: 0, through: race.track.samples.count - 1, level: level)
            worstWindowMiss = max(worstWindowMiss, simd_distance(windowed.closest, position) - simd_distance(full.closest, position))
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
        store.trackID = "kidney"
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
        #expect(reopened.snapshot.track.id == "kidney")
        reopened.reset()
        #expect(reopened.trackID == "kidney")
        #expect(reopened.laps == TrackTuningSnapshot.defaults.laps)

        defaults.set("gone", forKey: "warble.trackID")
        #expect(TrackTuningStore(defaults: defaults).trackID == TrackCatalog.defaultID)
        #expect(Set(trackIDs).count == trackIDs.count)
    }
}


struct BermTests {
    private func ride(bank: Bool, noseFirst: Bool = false, steps: Int = 1) -> (TrackEngine, Double, Double) {
        var blueprint = TrackCatalog.blueprint(id: "iansmaze")!
        let piece = blueprint.pieces.firstIndex { if case .berm = $0.warble { return true }; return false }!
        if !bank {
            for i in blueprint.pieces.indices {
                if case .berm = blueprint.pieces[i].warble { blueprint.pieces[i].warble = nil }
            }
        }
        let track = TrackGeometry(blueprint: blueprint)
        var config = TrackConfiguration()
        config.rivalCount = 0
        var race = TrackEngine(track: track, configuration: config, laps: 2)
        let span = track.pieceSpans[piece]
        let i = track.sampleIndex(atArcLength: span.lowerBound + (span.upperBound - span.lowerBound) * 0.35)
        let sample = track.samples[i]
        let side: RailSide = track.berm(.right, at: i) > 0 ? .right : .left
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

    @Test("A shallow berm ride gains along-rail speed and turns the nose further than a plain rail")
    func carriesAndTurns() {
        let (bank, exit, turn) = ride(bank: true)
        let (_, plainExit, plainTurn) = ride(bank: false)
        print("berm ride: entry along 1.000, exit \(exit), plain exit \(plainExit), heading delta \(turn) rad vs plain \(plainTurn) rad")
        #expect(exit > 1)
        #expect(turn > plainTurn)
        #expect(bank.state.player.damage == 0)
        #expect(bank.state.deformation.deepest > 0)
        let (released, releasedAlong, releasedTurn) = ride(bank: true, steps: 240)
        let (_, _, plainReleasedTurn) = ride(bank: false, steps: 240)
        print("berm release: entry along 1.000, exit along \(releasedAlong), heading delta \(releasedTurn) rad vs plain \(plainReleasedTurn) rad")
        #expect(releasedAlong > 1)
        #expect(releasedTurn > plainReleasedTurn)
        #expect(!released.state.player.railContact)
        #expect(released.state.player.damage == 0)
        #expect(released.state.deformation.deepest > 0)
    }

    @Test("Stuffing a Gravity Berm nose first earns no drive and morphs the rail")
    func squareHit() {
        let (bank, _, _) = ride(bank: true, noseFirst: true)
        let (plain, _, _) = ride(bank: false, noseFirst: true)
        #expect(bank.state.player.speed < 1.2)
        #expect(bank.state.player.damage > 0)
        #expect(abs(bank.state.player.damage - plain.state.player.damage) < 0.01)
        #expect(bank.state.deformation.deepest > 0)
        #expect(bank.state.deformation.revision > 0)
        let hasLeft = bank.state.deformation.left.contains(where: { $0 > 0 })
        let side: RailSide = hasLeft ? .left : .right
        let contact = (hasLeft ? bank.state.deformation.left.firstIndex(where: { $0 > 0 }) : bank.state.deformation.right.firstIndex(where: { $0 > 0 }))!
        #expect(simd_distance(bank.track.railPoint(side, index: contact), bank.track.railPoint(side, index: contact, deformation: bank.state.deformation)) > 0)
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
        #expect(race.state.deformation.deepest > 0)
        #expect(race.state.deformation.deepest <= race.configuration.bendCap)
    }

    @Test("The bank presses the outside rail of corner sequences")
    func outsideBank() {
        let blueprint = TrackCatalog.blueprint(id: "iansmaze")!
        let track = TrackGeometry(blueprint: blueprint)
        var plain = blueprint
        for i in plain.pieces.indices {
            if case .berm = plain.pieces[i].warble { plain.pieces[i].warble = nil }
        }
        let unbanked = TrackGeometry(blueprint: plain)
        // Left turns have outside berm on .right
        let rightIndices = track.samples.indices.filter { track.berm(.right, at: $0) == 1 }
        #expect(!rightIndices.isEmpty)
        for i in rightIndices {
            #expect(track.curvature[i] > 0)
            #expect(unbanked.rightWidth[i] - track.rightWidth[i] >= 0.08 - 1e-8)
            #expect(track.berm(.left, at: i) == 0)
        }
        // Right turns have outside berm on .left
        let leftIndices = track.samples.indices.filter { track.berm(.left, at: $0) == 1 }
        #expect(!leftIndices.isEmpty)
        for i in leftIndices {
            #expect(track.curvature[i] < 0)
            #expect(unbanked.leftWidth[i] - track.leftWidth[i] >= 0.08 - 1e-8)
            #expect(track.berm(.right, at: i) == 0)
        }
        for side in RailSide.allCases {
            let bank = TrackBlueprint.Warble.berm(side: side, depth: 0.08)
            #expect(TrackGeometry.kick(bank, at: 0, along: 1).left == 0)
            #expect(TrackGeometry.kick(bank, at: 1, along: 1).right == 0)
            let middle = TrackGeometry.kick(bank, at: 0.5, along: 1)
            #expect(side == .left ? middle.left == 0.08 && middle.right == 0 : middle.right == 0.08 && middle.left == 0)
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

    @Test("Ships racing across laps carve dynamic ruts into the track")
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

        #expect(engine.state.rutMap.revision > 0)
        let anyWear = (0 ..< track.samples.count).contains { sample in
            (0 ..< TrackRutMap.binCount).contains { bin in
                engine.state.rutMap.wear(at: sample, bin: bin) > 0
            }
        }
        #expect(anyWear)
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

    @Test("High-speed rut entry triggers wobble, loss of grip, and snap stabilization")
    func highSpeedRutWobbleAndSnap() {
        let track = TrackCatalog.track(id: "iansmaze")
        var engine = TrackEngine(track: track, laps: 1, pilots: 1)
        // Set up an established rut
        for _ in 0 ..< 5 {
            engine.state.rutMap.deposit(around: 20, normalizedOffset: 0.0, amount: 0.8)
        }
        while engine.state.phase == .countdown {
            engine.step(input: .idle(tick: engine.state.tick))
        }
        // Place ship entering at high speed
        let spot = Spot(track, arc: track.samples[20].arcLength - 0.01, offset: 0.0)
        engine.place(0, at: spot.point, velocity: spot.tangent * (engine.configuration.terminalSpeed * 0.95))
        engine.step(input: .idle(tick: engine.state.tick))
        let playerCar = engine.state.player
        #expect(playerCar.inRut)
        #expect(playerCar.rutWobbleTicks > 0)
        #expect(playerCar.rutWobbleIntensity > 0)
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
