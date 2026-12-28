import Foundation
import Testing
import simd
@testable import WARBLECore

/// Build 150 steered every thrown ship along its jump's curve at 14 per
/// second. On the jump tracks the autopilot then slammed into the far wall a
/// few ticks after the guide let go, and laps ran 20-35% slower ("it felt
/// like I was dragging"). The pull is now light by default, set in Race
/// Tuning ("Jump guidance"), and 0 is off.
@Suite("Jump guidance") struct JumpGuidanceTests {
    /// Build 149 (no guidance): autopilot, car 0, two laps, no rivals.
    /// `game` is game seconds to the flag; `hits` counts rail strikes.
    /// Measured with `jumpGuidance = 0`, which flies a jump exactly as 149.
    static let baselines: [(id: String, game: Double, hits: Int, clean: Bool)] = [
        // Re-baselined 2026-12-11 for berm-bowls-ruts (bowls, ruts, heavy bumps), measured
        // with jumpGuidance = 0 on the merged code. Was (game s, hits): gatepick 20.7/1,
        // outerbowl 17.5/1, whoopyard 20.6/0, itzakadoozie 107.2/15, wigglywoo 36.4/20,
        // floopfinity 46.6/12. Every track still finishes unwrecked.
        // 2026-12-11: Gate Pick, Outer Bowl and Whoop Yard were rebuilt with no jumps
        // (Ian: "I don't even like the concept anymore of the jump things"), so they
        // left this list. The autopilot grinds the rails on these in 149 too.
        // 2026-12-12 (sim 93, berm curve + squish): the bowls now turn the autopilot
        // back before the rail instead of letting it top the lip and grind, so these
        // laps got faster. Was (game s, hits): itzakadoozie 114.94/18, wigglywoo
        // 37.43/21, floopfinity 46.6/12.
        // 2026-12-26 (sim 132, the dial-in sheet): kickers are gone, so the
        // autopilot no longer zigzags off them. Was itzakadoozie 111.05,
        // wigglywoo 33.47, floopfinity 44.3.
        // 2026-12-28 (sim 139): Floopfinity scaled up 1.35x
        // (wider road, bigger corners). Was floopfinity 36.58/15.
        ("itzakadoozie", 65.5, 12, false),
        // 2026-12-28 (sim 140): lip rails charge slower and ruts hold looser. Was 29.24.
        ("wigglywoo", 31.28, 9, false),
        ("floopfinity", 44.58, 0, false),
    ]

    struct Run { var game: Double; var hits: Int; var wrecked: Bool; var finished: Bool }

    static func fly(_ id: String, tuning edit: (inout TrackTuningSnapshot) -> Void = { _ in }) -> Run {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = id
        tuning.rivalCount = 0
        tuning.laps = 2
        edit(&tuning)
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
        engine.state.phase = .racing
        engine.state.timeScale = 1
        var ticks = 0, hits = 0, striking = false
        while ticks < 120 * 400, engine.state.cars[0].finishSeconds == nil, !engine.state.cars[0].wrecked {
            engine.step(inputs: [:])
            ticks += 1
            let now = engine.state.cars[0].strikeCooldown > 0
            if now, !striking { hits += 1 }
            striking = now
        }
        let car = engine.state.cars[0]
        return Run(game: Double(ticks) * engine.configuration.stepDuration, hits: hits, wrecked: car.wrecked, finished: car.finishSeconds != nil)
    }

    @Test("The default pull keeps the jump tracks within 6% of build 149, with no wrecks and no new wall trap",
          arguments: baselines)
    func defaultKeepsBuild149Pace(baseline: (id: String, game: Double, hits: Int, clean: Bool)) {
        let run = Self.fly(baseline.id)
        #expect(run.finished && !run.wrecked, "\(baseline.id) must finish unwrecked")
        #expect(run.game <= baseline.game * 1.06, "\(baseline.id) took \(run.game)s against \(baseline.game)s in 149")
        #expect(run.game >= baseline.game * 0.9, "\(baseline.id) is implausibly fast: \(run.game)s against \(baseline.game)s")
        if baseline.clean {
            #expect(run.hits <= 3, "\(baseline.id) hit the rails \(run.hits) times")
        } else {
            #expect(run.hits <= baseline.hits + 5, "\(baseline.id) hit the rails \(run.hits) times against \(baseline.hits) in 149")
        }
    }

    @Test("Build 150's pull of 14 is what made the clean tracks slow: it stays out of the default")
    func theBuild150StrengthIsNotTheDefault() {
        #expect(TrackTuningSnapshot.defaultJumpGuidance < 14)
        #expect(TrackTuningSnapshot.defaults.configuration.tossCurveYaw == TrackTuningSnapshot.defaultJumpGuidance)
        #expect(TrackTuningSnapshot.defaults.configuration.tossCurveReach == TrackTuningSnapshot.defaultJumpGuidanceReach)
    }

    @Test("Zero guidance and zero reach are both off: they fly every jump track identically")
    func zeroIsOff() {
        // This used to compare against the build-149 numbers on the three supercross
        // tracks. Those tracks no longer have jumps, and on the remaining grinding tracks
        // (rail hits are chaotic, 18-21 per run) the 149 numbers are not an exact target,
        // so the invariant is that both ways of turning guidance off agree exactly.
        for baseline in Self.baselines.prefix(3) {
            let noYaw = Self.fly(baseline.id) { $0.jumpGuidance = 0 }
            let noReach = Self.fly(baseline.id) { $0.jumpGuidanceReach = 0 }
            #expect(noYaw.game == noReach.game, "\(baseline.id): \(noYaw.game)s vs \(noReach.game)s")
            #expect(noYaw.hits == noReach.hits, "\(baseline.id): \(noYaw.hits) hits vs \(noReach.hits)")
        }
    }

    @Test("The tuning value reaches the engine, clamped, and a bad value falls back to the default")
    func tuningIsHonored() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.jumpGuidance = 6
        tuning.jumpGuidanceReach = 0.45
        #expect(tuning.configuration.tossCurveYaw == 6)
        #expect(tuning.configuration.tossCurveReach == 0.45)
        tuning.jumpGuidance = 0
        #expect(tuning.configuration.tossCurveYaw == 0)
        // A saved or decoded value outside the slider is held to it.
        let wild = TrackTuningSnapshot(jumpGuidance: 99, jumpGuidanceReach: -3)
        #expect(wild.jumpGuidance == TrackTuningSnapshot.jumpGuidanceRange.upperBound)
        #expect(wild.jumpGuidanceReach == 0)
        let nan = TrackTuningSnapshot(jumpGuidance: .nan, jumpGuidanceReach: .infinity)
        #expect(nan.jumpGuidance == TrackTuningSnapshot.defaultJumpGuidance)
        #expect(nan.jumpGuidanceReach == TrackTuningSnapshot.defaultJumpGuidanceReach)
        #expect(TrackTuningSnapshot.jumpGuidanceRange.contains(0), "the slider must reach 0 (off)")
        #expect(TrackTuningSnapshot.jumpGuidanceRange.contains(TrackTuningSnapshot.defaultJumpGuidance))
    }

    @Test("guideThrow steers a ship on a curve by the tuned strength, and not at all at 0")
    func guideThrowReadsTheConfiguration() {
        let curve = TossCurve(from: SIMD2(0, 0), heading: SIMD2(1, 0), to: SIMD2(2, 0.6), heading: SIMD2(1, 0), strength: 1)
        let at = curve.points[curve.points.count / 4]
        var ship = CarState(position: .zero, heading: 0, sampleIndex: 0)
        ship.position = at + SIMD2(0, -0.05)
        ship.velocity = SIMD2(1, 0)
        ship.heading = 0
        var configuration = TrackConfiguration()
        configuration.tossCurveYaw = 0
        #expect(TrackEngine.guideThrow(ship, along: curve, configuration: configuration) == nil)
        configuration.tossCurveYaw = 1.5
        configuration.tossCurveReach = 0
        #expect(TrackEngine.guideThrow(ship, along: curve, configuration: configuration) == nil)
        configuration.tossCurveReach = 0.3
        let soft = TrackEngine.guideThrow(ship, along: curve, configuration: configuration)
        configuration.tossCurveYaw = 14
        let firm = TrackEngine.guideThrow(ship, along: curve, configuration: configuration)
        let softTurn = abs(atan2(soft?.velocity.y ?? 0, soft?.velocity.x ?? 1))
        let firmTurn = abs(atan2(firm?.velocity.y ?? 0, firm?.velocity.x ?? 1))
        #expect(soft != nil && firm != nil)
        #expect(softTurn > 0, "a light pull still turns the ship")
        #expect(firmTurn > softTurn * 4, "a firmer setting turns it harder (\(softTurn) vs \(firmTurn))")
    }

    @Test("Online every board flies the stock guidance: the host's slider is solo only")
    func onlineGuidanceIsLocked() throws {
        var host = TrackTuningSnapshot.defaults
        host.jumpGuidance = 5.5
        host.jumpGuidanceReach = 0.2
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        #expect(race.jumpGuidance == TrackTuningSnapshot.defaultJumpGuidance)
        #expect(race.jumpGuidanceReach == TrackTuningSnapshot.defaults.jumpGuidanceReach)
        #expect(race.configuration.tossCurveYaw == TrackTuningSnapshot.defaults.configuration.tossCurveYaw)
        // Even a host build that still sends its slider: the guest locks it.
        let bytes = try JSONEncoder().encode(WireEnvelope(sequence: 1, payload: .go(race: 0, tuning: host, series: GrandPrix(rounds: 1, cars: 2))))
        let echoed = try JSONDecoder().decode(WireEnvelope.self, from: bytes)
        guard case let .go(_, tuning, _, _) = echoed.payload else { Issue.record("not a go"); return }
        #expect(OnlineSeating.locked(tuning).jumpGuidance == TrackTuningSnapshot.defaultJumpGuidance)
    }

    @MainActor @Test("The saved setting round trips through Race Tuning and Reset restores the soft default")
    func storePersistsAndResets() throws {
        let suite = "jump-guidance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.jumpGuidance == TrackTuningSnapshot.defaultJumpGuidance)
        store.jumpGuidance = 7
        store.jumpGuidanceReach = 0.5
        let reopened = TrackTuningStore(defaults: defaults)
        #expect(reopened.jumpGuidance == 7)
        #expect(reopened.jumpGuidanceReach == 0.5)
        #expect(reopened.snapshot.jumpGuidance == 7)
        reopened.reset()
        #expect(reopened.jumpGuidance == TrackTuningSnapshot.defaultJumpGuidance)
        #expect(reopened.snapshot.jumpGuidanceReach == TrackTuningSnapshot.defaultJumpGuidanceReach)
    }
}
