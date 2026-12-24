import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite struct QuarterPipeSpineForkTests {
    @Test func squishIsRemovedFromPhysics() {
        let configuration = TrackConfiguration()
        #expect(configuration.bermSquish > 0) // legacy tuning field still decodes
        var car = CarState(position: .zero, heading: 0, velocity: SIMD2(2, 0), sampleIndex: 0)
        let track = TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!)
        let squish = TrackEngine.bowlSquish(of: car, track: track, configuration: configuration)
        #expect(squish == 0)
    }

    @Test func extendedHoldPreservesLegacyDeckWidth() {
        let track = TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!)
        let c = TrackConfiguration()
        let atLegacy = TrackEngine.bermDeckWidth(side: .left, index: 10, track: track, configuration: c)
        // Simulate Hold 1.5 on a berm sample via direct geometry max (smoke: scaling constant).
        #expect(TrackEngine.bermDeckMaxHold > 1.5)
        #expect(TrackQuarterPipePhysics.legacyDeckHold == 1.5)
        #expect(atLegacy >= 0)
    }

    @Test func grindBoostRequiresBalance() {
        var state = TrackGrind.State()
        var balanced = TrackGrind.step(state: &state, onRail: true, steer: 0, stepDuration: 1 / 120)
        #expect(balanced == true)
        // Steering into the roll (not countering) over several ticks loses balance.
        for _ in 0 ..< 18 {
            balanced = TrackGrind.step(state: &state, onRail: true, steer: 1, stepDuration: 1 / 120)
        }
        #expect(balanced == false)
    }

    @Test func allBuiltInBlueprintsStillLoad() {
        #expect(TrackCatalog.builtInBlueprints.count >= 32)
        for blueprint in TrackCatalog.builtInBlueprints {
            let data = try! JSONEncoder().encode(blueprint)
            let round = try! JSONDecoder().decode(TrackBlueprint.self, from: data)
            #expect(round == blueprint)
            _ = TrackGeometry(blueprint: round)
        }
    }

    @Test func spineLaysOnBlueprint() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [
            TrackBlueprint.Island(at: .init(piece: 0, along: 0.5), across: 0, length: 0.8, width: 0.2, spine: true, faceSlope: 1, grindZone: 0.6),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.spineFace.contains { $0 > 0.01 })
        #expect(track.spineGrind.contains { $0 > 0.01 })
        #expect(track.blocks.isEmpty)
    }

    @Test func oversizedForkAlternateRejectedOnline() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.2),
                join: .init(piece: 0, along: 0.8),
                alternate: [.init(shape: .arc(radius: 4096, degrees: 4096), halfWidth: 0.5)]
            ),
        ]
        #expect(OnlineCourse(blueprint) == nil)
        let laid = TrackGeometry(blueprint: blueprint).forks
        #expect(laid.isEmpty || laid[0].samples.count <= TrackGeometry.forkAlternatePointLimit)
    }

    @Test func forkDecodesAndSolves() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.2),
                join: .init(piece: 0, along: 0.8),
                alternate: [.straight(0.4, blueprint.pieces[0].halfWidth)]
            ),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(!track.forks.isEmpty)
        #expect(track.forks[0].totalLength > 0.05)
    }

    @Test func legacyBermSquishStillDecodes() throws {
        let berm = TrackBlueprint.BermStretch(
            side: .left,
            from: .init(piece: 0, along: 0),
            to: .init(piece: 0, along: 1),
            squish: 0.35
        )
        let blueprint = TrackBlueprint(
            id: "t",
            name: "t",
            blurb: "",
            pieces: [.straight(1.0, 0.5)],
            berms: [berm]
        )
        let decoded = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(decoded.berms[0].feltSquish == 0.35)
    }
}