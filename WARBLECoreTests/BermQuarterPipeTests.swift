import XCTest
import simd
@testable import WARBLECore

final class BermQuarterPipeTests: XCTestCase {
    func testEndFadeIsZeroAtTheEndsAndFullInside() {
        XCTAssertEqual(BermQuarterPipe.endFade(back: 0, ahead: 3), 0)
        XCTAssertEqual(BermQuarterPipe.endFade(back: 3, ahead: 0), 0)
        XCTAssertEqual(BermQuarterPipe.endFade(back: 2, ahead: 2), 1)
        let quarter = BermQuarterPipe.endFade(back: BermQuarterPipe.endFadeLength / 4, ahead: 3)
        let half = BermQuarterPipe.endFade(back: BermQuarterPipe.endFadeLength / 2, ahead: 3)
        XCTAssertGreaterThan(quarter, 0)
        XCTAssertLessThan(quarter, half)
        XCTAssertEqual(half, 0.5, accuracy: 1e-9)
    }

    func testAShortBermStillReachesFullFaceInItsMiddle() {
        // 0.4 long: each fade takes 40% of it, so the middle is full.
        XCTAssertEqual(BermQuarterPipe.endFade(back: 0.2, ahead: 0.2), 1, accuracy: 1e-9)
    }

    func testEndFadesMeasureTheWholeRunNotTheRange() {
        // A run from 10 to 89 on a 100-sample lap, 0.02 per sample.
        let exists: (Int) -> Bool = { (10 ..< 90).contains($0) }
        let whole = BermQuarterPipe.endFades(range: 0 ..< 100, count: 100, segment: { _ in 0.02 }, exists: exists)
        // Two chunks that split the run give the same fades.
        let first = BermQuarterPipe.endFades(range: 0 ..< 50, count: 100, segment: { _ in 0.02 }, exists: exists)
        let second = BermQuarterPipe.endFades(range: 50 ..< 100, count: 100, segment: { _ in 0.02 }, exists: exists)
        XCTAssertEqual(whole, first + second)
        XCTAssertEqual(whole[5], 0)
        XCTAssertEqual(whole[10], 0, accuracy: 1e-9)
        XCTAssertEqual(whole[50], 1, accuracy: 1e-9)
        XCTAssertLessThan(whole[12], whole[20])
        XCTAssertLessThan(whole[87], whole[80])
    }

    func testARingNeverFadesAndWrapsAcrossTheLine() {
        let ring = BermQuarterPipe.endFades(range: 0 ..< 40, count: 40, segment: { _ in 0.05 }, exists: { _ in true })
        XCTAssertTrue(ring.allSatisfy { $0 == 1 })
        // A run across the line: samples 35...39 and 0...4.
        let across = BermQuarterPipe.endFades(range: 0 ..< 40, count: 40, segment: { _ in 0.05 }, exists: { $0 >= 35 || $0 < 5 })
        XCTAssertGreaterThan(across[0], across[3])
        XCTAssertGreaterThan(across[39], across[36])
        XCTAssertEqual(across[20], 0)
    }

    func testFlatGroundMeasuresItsOwnWidth() {
        let table = BermQuarterPipe.surfaceTable(lipGrade: 0, exponent: 3, depth: 0.45, reach: 0.5)
        XCTAssertEqual(table.last!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(BermQuarterPipe.surfaceDistance(table, reach: 0.5, at: 0.2), 0.2, accuracy: 1e-9)
    }

    /// Seen from above, equal steps over the bowl get closer together up
    /// the face, and a steeper berm packs them tighter at the lip while
    /// leaving the near-flat foot almost alone.
    func testHatchPacksTowardTheLipAndTighterOnASteeperBerm() {
        func spacing(lip: Double, at x: Double) -> Double {
            let table = BermQuarterPipe.surfaceTable(lipGrade: lip, exponent: 3, depth: 0.45, reach: 0.5)
            let dx = 0.005
            return dx / (BermQuarterPipe.surfaceDistance(table, reach: 0.5, at: x + dx) - BermQuarterPipe.surfaceDistance(table, reach: 0.5, at: x))
        }
        let stock = BermQuarterPipe.stockLipGrade
        XCTAssertLessThan(spacing(lip: stock, at: 0.43), spacing(lip: stock, at: 0.1))
        XCTAssertLessThan(spacing(lip: 2 * stock, at: 0.43), spacing(lip: stock, at: 0.43))
        XCTAssertLessThan(spacing(lip: stock, at: 0.43), spacing(lip: 0.45 * stock, at: 0.43))
        XCTAssertEqual(spacing(lip: 2 * stock, at: 0.05), spacing(lip: 0.45 * stock, at: 0.05), accuracy: 0.01)
    }

    func testHatchRisesOutOfTheRoad() {
        XCTAssertEqual(BermQuarterPipe.hatchInk(localGrade: 0), 0)
        XCTAssertEqual(BermQuarterPipe.hatchInk(localGrade: BermQuarterPipe.stockLipGrade), 1)
        var last = 0.0
        for k in 1 ... 20 {
            let ink = BermQuarterPipe.hatchInk(localGrade: Double(k) * BermQuarterPipe.hatchFull / 20)
            XCTAssertGreaterThanOrEqual(ink, last)
            last = ink
        }
        // A steeper berm shows its hatch further down the same face.
        func firstInk(lip: Double) -> Double {
            (0 ... 100).map { Double($0) / 100 }.first {
                BermQuarterPipe.hatchInk(localGrade: BermQuarterPipe.grade(lipGrade: lip, exponent: 3, depth: 1, at: $0)) > 0.5
            } ?? 1
        }
        XCTAssertLessThan(firstInk(lip: 2.85), firstInk(lip: 1.42))
        XCTAssertLessThan(firstInk(lip: 1.42), firstInk(lip: 0.64))
    }

    func testSoftFaceRisesFromItsInnerEdge() {
        XCTAssertEqual(BermQuarterPipe.riseFromInner(0), 0)
        XCTAssertEqual(BermQuarterPipe.riseFromInner(1), 1)
        XCTAssertLessThan(BermQuarterPipe.riseFromInner(0.2), BermQuarterPipe.riseFromInner(0.6))
    }

    /// A painted berm on a real track eases in and out: the face is nothing
    /// at the run's first and last samples and full in its middle.
    func testAPaintedBermEasesInAtBothEnds() throws {
        let configuration = TrackTuningSnapshot.defaults.configuration
        let blueprint = TrackBlueprint(id: "quarter_pipe", name: "Quarter Pipe", blurb: "", pieces: [
            .straight(1.6, 0.45), .left(1.0, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45),
        ], berms: [.init(side: .right, from: .init(piece: 1, along: 0), to: .init(piece: 1, along: 1))])
        XCTAssertNil(TrackGeometry.validate(blueprint: blueprint))
        let track = TrackGeometry(blueprint: blueprint)
        let count = track.samples.count
        let exists: (Int) -> Bool = { TrackEngine.bowlProfile(side: .right, index: $0, track: track, configuration: configuration) != nil }
        let fades = BermQuarterPipe.endFades(range: 0 ..< count, count: count, segment: { track.segmentLength[$0] }, exists: exists)
        let starts = (0 ..< count).filter { exists($0) && !exists(($0 - 1 + count) % count) }
        let ends = (0 ..< count).filter { exists($0) && !exists(($0 + 1) % count) }
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(ends.count, 1)
        let start = try XCTUnwrap(starts.first), end = try XCTUnwrap(ends.first)
        XCTAssertEqual(fades[start], 0, accuracy: 1e-9)
        XCTAssertLessThan(fades[end], 0.05)
        let middle = track.sampleIndex(atArcLength: try XCTUnwrap(track.arcLength(of: .init(piece: 1, along: 0.5))))
        XCTAssertEqual(fades[middle], 1, accuracy: 1e-9)
    }

    /// Burning round a corner's berm carries a ship up onto its lip rail,
    /// which no longer holds it; a jump takes speed up the face.
    func testCornerBurnTakesTheLipRail() {
        var engine = RailFeelTests.riding(
            RailFeelTests.lab([RailFeelTests.cornerBerm]),
            piece: RailFeelTests.corner,
            along: 0.02,
            speed: 2.0,
            configuration: RailFeelTests.configuration()
        )
        var locked = 0
        for _ in 0 ..< 800 {
            let off = RailFeelTests.noseOff(engine)
            let torque = off < -0.02 ? 1.0 : off > 0.02 ? -1.0 : 0.0
            engine.step(input: PlayerInput(tick: 0, torque: torque, thrust: true))
            locked += engine.state.player.grind.active ? 1 : 0
        }
        // It reaches the rail and is not held there (Ian 2026-12-27).
        XCTAssertGreaterThan(locked, 3, "on the lip rail for \(locked) ticks")
        XCTAssertLessThan(locked, 60, "on the lip rail for \(locked) ticks")
    }

    func testHoldDeckLaunchesOffTheRail() throws {
        var berm = RailFeelTests.straightBerm
        berm.deck = 1.2
        let track = RailFeelTests.lab([berm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let configuration = RailFeelTests.configuration()
        let width = track.halfWidth(.right, index: index)
        let limit = width - configuration.shipRadius
        let face = try! XCTUnwrap(TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: configuration))
        XCTAssertGreaterThan(face.deck, 0)
        let railOffset = -limit
        var car = CarState(
            position: sample.point + sample.normal * railOffset,
            heading: atan2(sample.tangent.y, sample.tangent.x),
            sampleIndex: index
        )
        car.velocity = sample.tangent * 0.6 - sample.normal * 3.8
        let placement = track.placement(of: car.position, near: index)
        _ = TrackEngine.bowl(&car, side: .right, placement: placement, width: width, limit: limit, track: track, configuration: configuration)
        var air = try XCTUnwrap(car.bermAirborne)
        XCTAssertEqual(air.height, 0, accuracy: 1e-9)
        XCTAssertEqual(simd_dot(car.velocity, sample.tangent), 0.6, accuracy: 1e-5)
        var peak = 0.0, ticks = 0, down = false
        while !down, ticks < 480 {
            down = TrackEngine.stepBermAirborne(&car, air: &air, track: track, configuration: configuration)
            peak = max(peak, air.height)
            ticks += 1
        }
        XCTAssertTrue(down)
        // Down on the rail it left, its takeoff speed back along the nose.
        XCTAssertEqual(simd_dot(car.position - sample.point, sample.normal), railOffset, accuracy: 1e-6)
        XCTAssertGreaterThan(simd_dot(car.velocity, sample.tangent), 0.6 + 1)
        XCTAssertGreaterThan(peak, 2 * configuration.shipRadius)
    }

    /// On the curved face below a Hold deck, bowl pull still runs (flat skip is lip-only).
    func testDeckTransitionStillPullsTheFace() throws {
        var berm = RailFeelTests.straightBerm
        berm.deck = 1.2
        let track = RailFeelTests.lab([berm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let configuration = RailFeelTests.configuration()
        let width = track.halfWidth(.right, index: index)
        let limit = width - configuration.shipRadius
        let face = try XCTUnwrap(TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: configuration))
        XCTAssertGreaterThan(face.deck, 0)
        let offset = -(face.foot + face.depth * 0.45)
        var car = CarState(position: sample.point + sample.normal * offset, heading: atan2(sample.tangent.y, sample.tangent.x), sampleIndex: index)
        car.velocity = sample.tangent * 0.55 - sample.normal * 0.35
        let before = car.velocity
        let placement = track.placement(of: car.position, near: index)
        _ = TrackEngine.bowl(&car, side: .right, placement: placement, width: width, limit: limit, track: track, configuration: configuration)
        XCTAssertGreaterThan(simd_dot(car.velocity - before, sample.normal), 1e-6)
    }
}

extension BermQuarterPipeTests {
    func testAirborneFlagsSurviveKeyframesAndDeltas() throws {
        let race = TrackEngine(track: TrackCatalog.track(id: "oval"), configuration: TrackConfiguration(), laps: 1)
        var field = race.state
        let keyframe = RaceSnapshot(field)
        for side in RailSide.allCases {
            for speed in [-1.22, -0.013, 0.0, 0.017, 1.23] {
                field.tick += 1
                field.cars[0].forkBranch = 1
                field.cars[0].grind.active = true
                field.cars[0].grind.balanced = true
                field.cars[0].bermAirborne = BermAirborne(side: side, height: 0.15237, verticalSpeed: speed, faceIndex: 0)
                let snapshot = RaceSnapshot(field)
                let delta = try XCTUnwrap(SnapshotDelta(from: snapshot, base: keyframe))
                for packet in [snapshot, try XCTUnwrap(delta.applied(to: keyframe))] {
                    let guest = packet.state(deformation: field.deformation).player
                    XCTAssertEqual(guest.forkBranch, 1)
                    XCTAssertTrue(guest.grind.active && guest.grind.balanced)
                    let air = try XCTUnwrap(guest.bermAirborne)
                    XCTAssertEqual(air.side, side)
                    XCTAssertEqual(air.height, 0.15237, accuracy: 0.000001)
                    XCTAssertEqual(air.verticalSpeed, speed, accuracy: 0.00001)
                }
            }
        }
    }
}
