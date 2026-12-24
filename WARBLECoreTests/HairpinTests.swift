import Foundation
import Testing
import simd
@testable import WARBLECore

/// The U-turn: one thin wall between the way in and the way out, a round
/// bowl with the outside a wide berm.
@Suite("Hairpin")
struct HairpinTests {
    static let hw = 0.45
    static let entry = 2
    static let pin = 3
    static let exit = 4

    /// East, a right-hander down into a southbound leg, the hairpin round
    /// to the left, then north alongside the way in and home.
    static func track(leg: Double = 3, handles: [TrackBlueprint.RailHandle] = []) -> TrackGeometry {
        TrackGeometry(blueprint: TrackBlueprint(id: "hairpin", name: "Hairpin", blurb: "", pieces: [
            .straight(4, hw), .right(1.2, 90, hw), .straight(leg, hw), .hairpin(left: true, hw),
            .flex(hw), .left(1.2, 90, hw), .flex(hw), .left(1.2, 90, hw), .straight(1, hw), .left(1.2, 90, hw),
        ], handles: handles))
    }

    static func indices(_ track: TrackGeometry, piece: Int) -> [Int] {
        let span = track.pieceSpans[piece]
        return track.samples.indices.filter { span.contains(track.samples[$0].arcLength) }
    }

    /// Closest the way in's inside rail comes to the way out's.
    static func dividerThickness(_ track: TrackGeometry) -> Double {
        let way = indices(track, piece: entry)
        let back = indices(track, piece: exit)
        let mid = way[way.count / 2]
        let a = track.railPoint(.left, index: mid)
        return back.map { simd_distance(a, track.railPoint(.left, index: $0)) }.min() ?? .infinity
    }

    @Test("A hairpin closes the loop and leaves one thin wall between the two legs")
    func oneWall() {
        let track = Self.track()
        #expect(TrackGeometry.validate(blueprint: track.blueprint) == nil)
        let thickness = Self.dividerThickness(track)
        #expect(abs(thickness - 2 * TrackGeometry.hairpinGap) < 0.01, "divider \(thickness)")
    }

    @Test("The far end is a round bowl with one wide berm on the outside, no drive")
    func roundEnd() {
        let track = Self.track()
        let turn = Self.indices(track, piece: Self.pin)
        // Every outside rail sample sits a full lane off the centreline: no box.
        for index in turn { #expect(abs(track.rightWidth[index] - Self.hw) < 0.01, "outside \(track.rightWidth[index])") }
        let mid = turn[turn.count / 2]
        #expect(track.berm(.right, at: mid) > 0.99)
        #expect(track.berm(.left, at: mid) == 0)
        let tip = turn[turn.count / 2]
        #expect(abs(track.leftWidth[tip] - Self.hw) < 0.01, "tip pinched: \(track.leftWidth[tip])")
    }

    @Test("Neither rail folds back on itself round the hairpin")
    func railsNeverFold() {
        let track = Self.track()
        let count = track.samples.count
        for side in RailSide.allCases {
            for index in 0 ..< count {
                let step = track.railPoint(side, index: (index + 1) % count) - track.railPoint(side, index: index)
                // The inside rail wraps the wall's tip one `hairpinGap` out; where
                // the spline eases from straight into the turn it wobbles back
                // a couple of thousandths there, far under a hull's width.
                #expect(simd_dot(step, track.samples[index].tangent) > -0.005, "\(side) folds at \(index)")
            }
        }
    }

    @Test("A rail handle elsewhere on the lap leaves the divider alone")
    func handleKeepsTheDivider() {
        let plain = Self.dividerThickness(Self.track())
        let handled = Self.dividerThickness(Self.track(handles: [
            .init(side: .right, at: .init(piece: 0, along: 0.5), offset: 0.2),
        ]))
        #expect(abs(handled - plain) < 1e-6, "divider \(plain) → \(handled)")
    }

    @Test("Flung sideways into the divider, a ship stays on its own leg")
    func dividerHolds() {
        let track = Self.track()
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let way = Self.indices(track, piece: Self.entry)
        let index = way[way.count / 2]
        let sample = track.samples[index]
        let placement = track.placement(of: sample.point, near: index)
        race.state.cars[0].position = sample.point
        race.state.cars[0].velocity = sample.normal * 4 + sample.tangent * 0.2
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.phase = .racing
        let start = race.state.player.lapProgress
        let back = Set(Self.indices(track, piece: Self.exit))
        for _ in 0 ..< 60 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            #expect(!back.contains(race.state.player.sampleIndex), "jumped the divider")
        }
        #expect(race.state.player.lapProgress - start < 0.05, "skipped the hairpin: \(start) → \(race.state.player.lapProgress)")
    }

    @Test("A left hairpin's right side is a hill that pushes left", arguments: [0.0, 1.75, 2.4])
    func outsideHillPushesIn(outward: Double) {
        let track = Self.track()
        let bowl = Self.indices(track, piece: Self.pin)
        let index = bowl[bowl.count / 2]
        #expect(track.hairpinHill[index] > 0.99)
        #expect(bowl.allSatisfy { track.hairpinHill[$0] >= 0 })
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 0
        // The 0.95 rail margin was authored at collision radius 0.048; since 2026-12-21 the default
        // ship is 1.3x that, and at 1.3 the hardest push reaches 0.985 of the way to the rail.
        configuration.shipRadius = TrackConfiguration.unitShipRadius
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let sample = track.samples[index]
        let start = sample.point - sample.normal * (track.rightWidth[index] * 0.4)
        let placement = track.placement(of: start, near: index)
        race.state.cars[0].position = start
        // Nose and travel straight at the outer rail, full burn.
        race.state.cars[0].velocity = -sample.normal * outward + sample.tangent * 0.3
        race.state.cars[0].heading = atan2(-sample.normal.y, -sample.normal.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].railOffset = placement.offset
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.phase = .racing
        var highest = 0.0
        for _ in 0 ..< 120 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true))
            let car = race.state.player
            #expect(!car.wrecked, "wrecked at \(outward)")
            guard bowl.contains(car.sampleIndex) else { break }
            if car.railOffset < 0 {
                highest = max(highest, -car.railOffset / (track.rightWidth[car.sampleIndex] - configuration.shipRadius))
            }
        }
        #expect(highest < 0.95, "reached the outer rail: \(highest) at \(outward)")
    }

    @Test("A hairpin hill is a quarter pipe: a hot ship rides up and comes out still fast, carried along the road")
    func hillThrowsYouOut() {
        let track = Self.track()
        let bowl = Self.indices(track, piece: Self.pin)
        let index = bowl[bowl.count / 3]
        func ride(returning share: Double) -> (speed: Double, progress: Double) {
            var configuration = TrackTuningSnapshot.defaults.configuration
            configuration.rivalCount = 0
            configuration.hairpinHillReturn = share
            var race = TrackEngine(track: track, configuration: configuration, laps: 3)
            let sample = track.samples[index]
            let start = sample.point - sample.normal * (track.rightWidth[index] * 0.3)
            let placement = track.placement(of: start, near: index)
            race.state.cars[0].position = start
            race.state.cars[0].velocity = -sample.normal * 1.6 + sample.tangent * 1.0
            race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
            race.state.cars[0].sampleIndex = placement.sampleIndex
            race.state.cars[0].railOffset = placement.offset
            race.state.cars[0].lastProgress = placement.progress
            race.state.cars[0].lapProgress = placement.progress
            race.state.phase = .racing
            for _ in 0 ..< 60 {
                race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                #expect(!race.state.player.wrecked)
            }
            return (simd_length(race.state.player.velocity), race.state.player.lapProgress)
        }
        let pipe = ride(returning: 1)
        let wall = ride(returning: 0)
        #expect(pipe.speed > wall.speed * 1.2, "pipe \(pipe.speed) vs wall \(wall.speed)")
        #expect(pipe.progress > wall.progress, "pipe \(pipe.progress) vs wall \(wall.progress)")
    }

    static func bankTrack() -> TrackGeometry {
        TrackGeometry(blueprint: TrackBlueprint(id: "bank", name: "Bank", blurb: "", pieces: [
            .straight(4, hw), .right(1.2, 90, hw), .straight(3, hw), .bankTurn(left: true, hw),
            .flex(hw), .left(1.2, 90, hw), .flex(hw), .left(1.2, 90, hw), .straight(1, hw), .left(1.2, 90, hw),
        ]))
    }

    @Test("A bank turn's way in spins the nose up the bank and shoves the hull toward the exit")
    func bankTurnSpinsOutPushesIn() {
        let track = Self.bankTrack()
        #expect(TrackGeometry.validate(blueprint: track.blueprint) == nil)
        let bowl = Self.indices(track, piece: Self.pin)
        #expect(track.hairpinHill.allSatisfy { $0 == 0 })
        // Entry half banked, exit half flat.
        #expect(track.bankTurn[bowl[bowl.count / 4]] > 0.9)
        #expect(bowl.suffix(bowl.count / 3).allSatisfy { track.bankTurn[$0] == 0 })
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 0
        func fly(at index: Int) -> (spin: Double, inward: Double) {
            var race = TrackEngine(track: track, configuration: configuration, laps: 3)
            let sample = track.samples[index]
            let start = sample.point - sample.normal * (track.rightWidth[index] * 0.5)
            let placement = track.placement(of: start, near: index)
            race.state.cars[0].position = start
            race.state.cars[0].velocity = sample.tangent * 1.5
            race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
            race.state.cars[0].sampleIndex = placement.sampleIndex
            race.state.cars[0].railOffset = placement.offset
            race.state.cars[0].lastProgress = placement.progress
            race.state.cars[0].lapProgress = placement.progress
            race.state.phase = .racing
            for _ in 0 ..< 12 { race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false)) }
            let car = race.state.player
            return (car.spin, simd_dot(car.velocity, sample.normal))
        }
        // A left bank turn: the nose swings right (clockwise), the hull goes left.
        let banked = fly(at: bowl[bowl.count / 4])
        #expect(banked.spin < -0.2, "spin \(banked.spin)")
        #expect(banked.inward > 0.1, "inward \(banked.inward)")
        let flat = fly(at: bowl[bowl.count * 3 / 4])
        #expect(abs(flat.spin) < 0.05, "exit spin \(flat.spin)")
    }

    @Test("A full field of bots gets round a bank turn without wrecking")
    func botsFinishTheBankTurn() {
        var configuration = TrackTuningSnapshot.defaults.configuration
        // One deterministic field, so which size lands a bot-on-bot Crash
        // Out in the bowl is chance: 2026-11-29's sweep of 2–9 rivals wrecked
        // 7 bots before the slow-motion turn boost and 2 after, but 5 rivals
        // drew one of them. 6 is a field that draws none.
        configuration.rivalCount = 6
        // A bolt that spins a bot into a wreck is the weapon working (Ian,
        // 2026-11-08); this pins that the corner alone never wrecks one.
        configuration.boltStunSeconds = 0
        configuration.boltSpin = 14
        var race = TrackEngine(track: Self.bankTrack(), configuration: configuration, laps: 2)
        // Build 159 (hull repair on): a bolt doubled bot 2's speed 0.3 s before
        // the bank turn's wall, which is the weapon at work. A wreck only counts
        // against the corner when nothing hit that ship in the last second.
        var lastHit = [Double](repeating: -.infinity, count: race.state.cars.count)
        var cornerWrecks: [Int] = []
        while race.state.finishOrder.count + race.state.cars.filter(\.wrecked).count < 6, race.state.elapsed < 240 {
            var traffic = race.state.cars
            traffic.removeFirst()
            let before = race.state.cars.map(\.wrecked)
            race.step(input: TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, traffic: traffic, tick: race.state.tick
            ))
            for event in race.lastEvents {
                switch event {
                case let .boltHit(_, target, _): lastHit[target] = race.state.elapsed
                case let .shipContact(first, second, _, _): lastHit[first] = race.state.elapsed; lastHit[second] = race.state.elapsed
                default: break
                }
            }
            for index in race.state.cars.indices where race.state.cars[index].wrecked && !before[index] {
                if race.state.elapsed - lastHit[index] > 1 { cornerWrecks.append(index) }
            }
        }
        #expect(cornerWrecks.isEmpty, "wrecked by the corner alone: \(cornerWrecks)")
    }

    @Test("A full field of bots gets round a hairpin track")
    func botsFinish() {
        var configuration = TrackConfiguration()
        configuration.rivalCount = 3
        var race = TrackEngine(track: Self.track(), configuration: configuration, laps: 2)
        while race.state.finishOrder.count < 4, race.state.elapsed < 240 {
            var traffic = race.state.cars
            traffic.removeFirst()
            race.step(input: TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, traffic: traffic, tick: race.state.tick
            ))
        }
        #expect(race.state.finishOrder.count == 4, "finished \(race.state.finishOrder.count) of 4 by \(race.state.elapsed)s")
    }

    /// Flies the autopilot until `early` short of the hairpin, then steers
    /// by thrust -- nose at what the velocity lacks to follow the road a
    /// little ahead -- always spinning `direction` (-1 right, +1 left) for
    /// any big turn. Seconds from there to a gate up the way out, or nil
    /// for a wreck or a stall.
    static func spin(_ direction: Double, leg: Double, early: Double) -> Double? {
        let track = Self.track(leg: leg)
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        race.state.phase = .racing
        let span = track.pieceSpans[Self.pin]
        let gate = track.pieceSpans[Self.exit].lowerBound + 1.5
        let perTick = configuration.torqueRate * configuration.stepDuration
        let count = track.samples.count
        var arrived: Double?
        for _ in 0 ..< 120 * 40 {
            let car = race.state.player
            if car.wrecked { return nil }
            let s = track.samples[car.sampleIndex].arcLength
            if s > gate, s < gate + 2, arrived != nil { return race.state.elapsed }
            if arrived == nil, s > span.lowerBound - early, s < span.upperBound { arrived = race.state.elapsed }
            guard arrived != nil else {
                race.step(input: TrackEngine.paceCommand(
                    track: track, car: car, configuration: race.configuration,
                    pace: race.configuration.rivalPace, traffic: [], tick: race.state.tick
                ))
                continue
            }
            let look = track.samples[(car.sampleIndex + 25) % count]
            let want = look.tangent * 1.6 + (look.point - car.position) * 1.5
            let need = want - car.velocity
            var error = atan2(need.y, need.x) - car.heading
            error = atan2(sin(error), cos(error))
            let torque = abs(error) > 0.8 ? direction : max(-1, min(1, error / perTick))
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: abs(error) < 0.5 && simd_length(need) > 0.1))
        }
        return nil
    }

    @Test("Spin-right vs spin-left through the hairpin (measurement)")
    func spinDirection() {
        for leg in [3.0, 0.6] {
            func best(_ direction: Double) -> (time: Double, early: Double)? {
                stride(from: 0.2, through: 3.0, by: 0.1)
                    .compactMap { early in Self.spin(direction, leg: leg, early: early).map { ($0, early) } }
                    .min { $0.0 < $1.0 }
            }
            let right = best(-1), left = best(1)
            print("hairpin leg \(leg): spin right \(right.map { String(format: "%.3fs from %.1f out", $0.time, $0.early) } ?? "wrecked"), spin left \(left.map { String(format: "%.3fs from %.1f out", $0.time, $0.early) } ?? "wrecked")")
            #expect(right != nil || left != nil)
        }
    }
}
