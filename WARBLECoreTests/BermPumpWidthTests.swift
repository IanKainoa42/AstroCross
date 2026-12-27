import Foundation
import Testing
import simd
@testable import WARBLECore

/// Stage A (sim 98): the berm pump, the doubled bowl width and the berm
/// drive that finally pays.
@Suite("Berm pump and width") struct BermPumpWidthTests {
    @Test func higherGlideDescentsGiveMoreForwardSpeed() {
        for mode in GlideMode.allCases {
            var tuning = TrackTuningSnapshot.defaults
            tuning.glideMode = mode
            var c = tuning.configuration
            c.bermFaceGrip = 0
            #expect(c.bermPump == tuning.bermPump)
            let low = Self.descend(from: 0.45, lateral: 0.25, configuration: c)
            let high = Self.descend(from: 0.95, lateral: 0.25, configuration: c)
            #expect(low.forward > 0 && high.forward > low.forward)
            #expect(high.forward <= high.climb * c.bermPump * c.bermBowlReturn)
        }
    }

    @Test func softFaceAndActiveHoldAreSeparate() throws {
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let i = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[i]
        var c = TrackTuningSnapshot.defaults.configuration
        c.bermFaceGrip = 0
        c.bermHold = 0.5
        c.bermSquish = 0.8
        let face = try #require(TrackEngine.bowlProfile(side: .right, index: i, track: track, configuration: c))
        let wear = TrackEngine(track: track, configuration: c, laps: 1).state.deformation
        var car = CarState(position: sample.point, heading: 0, sampleIndex: i)
        car.velocity = sample.tangent * 0.5
        func at(_ h: Double) -> (Double, Bool) {
            car.railOffset = -(face.foot + face.depth * h)
            car.position = sample.point + sample.normal * car.railOffset
            return (TrackEngine.bowlSquish(of: car, track: track, configuration: c),
                    TrackEngine.bermPullActive(car, track: track, configuration: c, deformation: wear))
        }
        #expect(at(0.5).0 == 0)
        let soft = at(0.75)
        #expect(soft.0 > 0 && !soft.1)
        #expect(at(1).1)
        car.strikeCooldown = 1
        #expect(!at(1).1)
        car.strikeCooldown = 0
        GlideMode.float.apply(to: &c, start: 1, buildup: 1)
        let floating = at(1)
        #expect(floating.0 > 0 && !floating.1)
    }

    static func config(_ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> TrackConfiguration {
        var c = TrackTuningSnapshot.defaults.configuration
        c.bermFaceGrip = 0
        c.rivalCount = 0
        c.bermBowlCarve = 0
        c.bermSquish = 0
        tweak(&c)
        return c
    }

    /// Rides bowl() alone (no engine) down the lab straight's right berm
    /// from height to the foot. Kinetic energy gained along the road and
    /// across it, and the face's whole climb work (lip x depth / (curve+1)).
    static func descend(from height: Double, lateral: Double, along: Double = 0.3, configuration c: TrackConfiguration) -> (forward: Double, across: Double, climb: Double, ticks: Int) {
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let width = track.halfWidth(.right, index: index)
        let limit = width - c.shipRadius
        let face = TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: c)!
        let climb = TrackEngine.lipPull(face, configuration: c) * face.depth / (TrackEngine.curve(c) + 1)
        var car = CarState(position: sample.point - sample.normal * (face.foot + height * face.depth), heading: atan2(sample.tangent.y, sample.tangent.x), sampleIndex: index)
        car.velocity = sample.tangent * along + sample.normal * lateral
        let a0 = simd_dot(car.velocity, sample.tangent), l0 = simd_dot(car.velocity, sample.normal)
        var ticks = 0
        while ticks < 20000 {
            let placement = track.placement(of: car.position, near: car.sampleIndex)
            car.sampleIndex = placement.sampleIndex
            car.railOffset = placement.offset
            if (-placement.offset - face.foot) / face.depth <= 0 { break }
            _ = TrackEngine.bowl(&car, side: .right, placement: placement, width: width, limit: limit, track: track, configuration: c)
            car.position += car.velocity * c.stepDuration
            ticks += 1
        }
        let at = track.placement(of: car.position, near: car.sampleIndex)
        let a1 = simd_dot(car.velocity, at.tangent), l1 = simd_dot(car.velocity, at.normal)
        return ((a1 * a1 - a0 * a0) / 2, (l1 * l1 - l0 * l0) / 2, climb, ticks)
    }

    @Test("The pump pays per bit of height lost, not per tick: the same share whatever the speed down the face or the step")
    func pumpIsPaidByHeightLost() {
        let pump = 0.25
        var shares: [Double] = []
        var forwards: [Double] = []
        for lateral in [0.15, 0.6, 1.2] {
            for step in [1.0 / 120, 1.0 / 240] {
                let run = Self.descend(from: 0.95, lateral: lateral, configuration: Self.config { $0.bermPump = pump; $0.stepDuration = step })
                #expect(run.forward > 0)
                shares.append(run.forward / (run.forward + run.across))
                forwards.append(run.forward)
            }
        }
        // The share of the drop's work that went along the road is the knob.
        for share in shares { #expect(abs(share - pump) < 0.01, "pumped share \(share)") }
        // And the energy it gave is the same however long it took (a slow
        // slide spends ~8x the ticks of a fast one).
        let spread = (forwards.max()! - forwards.min()!) / forwards.max()!
        #expect(spread < 0.1, "forward energy \(forwards)")
        // Off, nothing goes along the road.
        let off = Self.descend(from: 0.95, lateral: 0.6, configuration: Self.config { $0.bermPump = 0 })
        #expect(abs(off.forward) < 1e-3, "unpumped forward \(off.forward)")
    }

    @Test("The pump is bounded by the climb: never more than pump x rebound of the face's work, and nothing on the way up")
    func pumpIsBoundedByTheClimb() {
        for pump in [0.25, 0.6] {
            let c = Self.config { $0.bermPump = pump }
            let run = Self.descend(from: 0.95, lateral: 0.05, configuration: c)
            // From just under the lip, where its rail no longer has the ship.
            let most = pump * c.bermBowlReturn * run.climb * pow(0.95, TrackEngine.curve(c) + 1)
            #expect(run.forward <= most * 1.02, "pump \(pump): \(run.forward) vs bound \(most)")
            #expect(run.forward > most * 0.9, "pump \(pump): \(run.forward) vs bound \(most)")
        }
        // Climbing: the face only slows the climb; nothing along the road.
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: span.lowerBound + 0.2)
        let sample = track.samples[index]
        let c = Self.config { $0.bermPump = 0.6 }
        let width = track.halfWidth(.right, index: index)
        let face = TrackEngine.bowlFace(side: .right, index: index, width: width, limit: width - c.shipRadius, track: track, configuration: c)!
        var car = CarState(position: sample.point - sample.normal * (face.foot + 0.5 * face.depth), heading: 0, sampleIndex: index)
        car.velocity = sample.tangent * 3 - sample.normal * 1
        let placement = track.placement(of: car.position, near: index)
        let along = simd_dot(car.velocity, placement.tangent)
        _ = TrackEngine.bowl(&car, side: .right, placement: placement, width: width, limit: width - c.shipRadius, track: track, configuration: c)
        #expect(abs(simd_dot(car.velocity, placement.tangent) - along) < 1e-9)
    }

    @Test("Coasting through a pumped corner gains a little over an unpumped one, and never much")
    func pumpedCoastsGainALittle() {
        func coast(_ pump: Double) -> (max: Double, mean: Double) {
            var configuration = TrackTuningSnapshot.defaults.configuration
            configuration.bermFaceGrip = 0
            configuration.rivalCount = 0
            configuration.bermPump = pump
            let radius = configuration.shipRadius
            var gains: [Double] = []
            for track in PredictableBermTests.tracks.prefix(4) {
                for index in stride(from: 0, to: track.samples.count, by: 97) {
                    for side in [RailSide.left, RailSide.right] {
                        let width = track.halfWidth(side, index: index)
                        guard !TrackEngine.throwsAhead(side: side, index: index, track: track), let face = TrackEngine.bowlFace(side: side, index: index, width: width, limit: width - radius, track: track, configuration: configuration) else { continue }
                        let sample = track.samples[index]
                        let a = 25.0 * .pi / 180
                        let direction = sample.tangent * cos(a) + sample.normal * (side.sign * sin(a))
                        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
                        PredictableBermTests.place(&race, track: track, position: sample.point + sample.normal * (side.sign * (face.foot - 0.01)), velocity: direction * 4, near: index)
                        var entered = false
                        for _ in 0 ..< 480 {
                            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                            let car = race.state.cars[0]
                            if car.wrecked { break }
                            let height = TrackEngine.bowlHeight(of: car, track: track, configuration: configuration)
                            if height > 0.02 { entered = true }
                            if entered, height <= 0 || side.sign * car.railOffset < face.foot - 0.02 {
                                gains.append(simd_dot(car.velocity, track.samples[car.sampleIndex].tangent) - 4 * cos(a))
                                break
                            }
                        }
                    }
                }
            }
            return (gains.max() ?? 0, gains.reduce(0, +) / Double(max(1, gains.count)))
        }
        let off = coast(0), on = coast(TrackTuningSnapshot.defaultBermPump)
        #expect(on.mean > off.mean, "pump on \(on.mean) vs off \(off.mean)")
        // A ship that tops the lip gets its climb back along the nose on
        // landing (sim 132), a little over 1 at this test speed.
        #expect(on.max < 1.25, "a coast came out \(on.max) faster")
    }

    @Test("Bowl width: the old 100% is the new 50%; 100% reaches across the road and the climb grows with it")
    func widthDoubles() {
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: span.lowerBound + 0.2)
        func face(_ share: Double) -> TrackEngine.BowlFace {
            let c = Self.config { $0.bermBowlWidth = share }
            let width = track.halfWidth(.right, index: index)
            return TrackEngine.bowlFace(side: .right, index: index, width: width, limit: width - c.shipRadius, track: track, configuration: c)!
        }
        let c = Self.config()
        let width = track.halfWidth(.right, index: index)
        let other = track.halfWidth(.left, index: index)
        // Share 1 (shown as 50%, the old 100%) reaches the centreline.
        #expect(abs(face(1).depth - width) < 1e-9)
        #expect(abs(face(1).foot + c.shipRadius) < 1e-9)
        // Share 2 (100%) reaches the other rail's riding line.
        #expect(abs(face(2).depth - (width + other - 2 * c.shipRadius)) < 1e-9)
        #expect(face(2).foot < -0.5 * other)
        // Half the width, half the depth.
        #expect(abs(face(0.5).depth * 2 - face(1).depth) < 1e-9)
        // The push at the lip stays; the climb grows with the depth.
        func climb(_ share: Double) -> Double {
            let cc = Self.config { $0.bermBowlWidth = share }
            return TrackEngine.lipPull(face(share), configuration: cc) * face(share).depth / (TrackEngine.curve(cc) + 1)
        }
        #expect(abs(TrackEngine.lipPull(face(1), configuration: c) - TrackEngine.lipPull(face(2), configuration: c)) < 1e-9)
        #expect(abs(climb(2) / climb(1) - face(2).depth / face(1).depth) < 1e-9)
        // Past the centreline a ship rides the far side's face.
        let cc = Self.config { $0.bermBowlWidth = 2 }
        let riding = TrackEngine.ridingBowl(offset: 0.3 * other, index: index, track: track, configuration: cc, width: { $0 == .left ? track.leftWidth[index] : track.rightWidth[index] })
        #expect(riding?.side == .right)
        #expect((riding?.height ?? 0) > 0)
        // Tuning: stock is share 1, the slider runs 0.2...2 and clamps.
        #expect(TrackTuningSnapshot.defaults.bermBowlWidth == 1)
        #expect(TrackTuningSnapshot.defaults.configuration.bermBowlWidth == 1)
        #expect(TrackTuningSnapshot(bermBowlWidth: 5).configuration.bermBowlWidth == 2)
        #expect(TrackTuningSnapshot(bermBowlWidth: 0).configuration.bermBowlWidth == 0.2)
    }

    @MainActor @Test("Berm pump is a Race Tuning knob: it reaches the engine and clamps; online it is the stock value")
    func pumpKnob() {
        #expect(TrackConfiguration().bermPump == TrackTuningSnapshot.defaultBermPump)
        #expect(TrackTuningSnapshot.defaults.configuration.bermPump == TrackTuningSnapshot.defaultBermPump)
        var tuning = TrackTuningSnapshot.defaults
        tuning.bermPump = 0.4
        #expect(tuning.configuration.bermPump == 0.4)
        #expect(TrackTuningSnapshot(bermPump: 9).bermPump == TrackTuningSnapshot.bermPumpRange.upperBound)
        #expect(TrackTuningSnapshot(bermPump: .nan).bermPump == TrackTuningSnapshot.defaultBermPump)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermPump == TrackTuningSnapshot.defaultBermPump)
        let defaults = UserDefaults(suiteName: "BermPumpWidthTests-\(UUID().uuidString)")!
        let store = TrackTuningStore(defaults: defaults)
        store.bermPump = 0.1
        store.bermBowlWidth = 1.6
        #expect(TrackTuningStore(defaults: defaults).snapshot.bermPump == 0.1)
        #expect(TrackTuningStore(defaults: defaults).snapshot.bermBowlWidth == 1.6)
        // The old width (share of the half road under the old key) is not read back.
        defaults.set(0.3, forKey: "warble.bermBowlWidth2")
        #expect(TrackTuningStore(defaults: defaults).bermBowlWidth == 1.6)
    }

    @Test("Berm drive pays now: riding a berm's rail gains speed, up to a fifth over the ship's own top speed")
    func bermDrivePays() {
        // The old cushioned rail (no bowl), so the ship is on the rail; no pump.
        func ride(_ drive: Double, speed: Double = 2) -> (final: Double, peak: Double) {
            let c = RailFeelTests.configuration { $0.bermDrive = drive; $0.bermBowlSlope = 0; $0.bermPump = 0 }
            var race = RailFeelTests.riding(RailFeelTests.lab([RailFeelTests.straightBerm]), piece: RailFeelTests.straight, along: 0.1, speed: speed, configuration: c)
            var contact = 0
            var peak = 0.0
            for _ in 0 ..< 60 {
                race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                if race.state.player.railContact { contact += 1 }
                peak = max(peak, race.state.player.speed)
            }
            #expect(contact > 30, "rode the rail \(contact) of 60 ticks")
            return (race.state.player.speed, peak)
        }
        let with = ride(0.22).final, without = ride(0).final
        #expect(with > without + 0.05, "drive \(with) vs none \(without)")
        let c = TrackTuningSnapshot.defaults.configuration
        #expect(c.burnTopSpeed > 5.5 && c.burnTopSpeed < 6.5, "full-burn top \(c.burnTopSpeed)")
        // The drive never takes a ship over the cap (this lab's own top speed).
        let lab = RailFeelTests.configuration()
        let top = lab.burnTopSpeed * (1 + lab.bermSpeedCap)
        #expect(top < 20, "lab cap \(top)")
        for start in [top - 0.001, top + 0.5] {
            let driven = ride(0.22, speed: start), plain = ride(0, speed: start)
            #expect(driven.peak <= max(plain.peak, top) + 1e-6, "from \(start): \(driven.peak) vs \(plain.peak)")
        }
    }
}
