import Testing
import simd
@testable import WARBLECore

struct BotTacticsTests {
    @Test func closingTrafficMakesBotLiftAndBrake() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 3)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.3, speed: 1)
        let input = BotTraffic.avoid(PlayerInput(tick: 0, torque: 0, thrust: true), context: CloseRacingFixtures.context(engine))
        #expect(!input.thrust && input.tractor)
        engine.state.cars[0].velocity = engine.state.cars[1].velocity
        let free = BotTraffic.avoid(PlayerInput(tick: 0, torque: 0, thrust: true), context: CloseRacingFixtures.context(engine))
        #expect(free.thrust && !free.tractor)
    }
    @Test func gridLaunchPrioritizesDriving() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 1)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.5, speed: 1)
        engine.state.elapsed = 0.5
        var driver = BotDriver(seed: 1)
        let input = driver.decide(CloseRacingFixtures.context(engine)).input
        #expect(!input.fire && !input.rope)
    }
    @Test func botTapsOnceForWallSwing() {
        var engine = CloseRacingFixtures.engine()
        let arc = CloseRacingFixtures.straight
        CloseRacingFixtures.place(&engine, car: 0, arc: arc - 2, speed: 0)
        CloseRacingFixtures.place(&engine, car: 1, arc: arc, speed: 0.5)
        let car = engine.state.cars[1], sample = engine.track.samples[car.sampleIndex]
        let anchor = engine.track.railPoint(.left, index: car.sampleIndex)
        engine.state.cars[1].heading = atan2(sample.normal.y, sample.normal.x) - 0.3  // ahead: a beam on a rail behind lets go at once
        var weapon = BotWeaponPlan()
        let route = BotRoute(maneuver: .wallSwing, normalizedOffset: 0, anchor: anchor, utility: 1)
        var taps = 0
        var sawRope = false
        for _ in 0..<100 {
            let input = weapon.apply(to: .idle(tick: engine.state.tick), route: route,
                context: CloseRacingFixtures.context(engine))
            if input.rope { taps += 1 }
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
            if engine.state.ropes.contains(where: { if case .wall = $0.target { return $0.owner == 1 }; return false }) { sawRope = true; break }
        }
        #expect(sawRope)
        #expect(taps == 1)
    }
    @Test func botAimsBeforeTappingInsteadOfHoldingToCharge() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0)
        let car = engine.state.cars[1]
        let route = BotRoute(maneuver: .wallSwing, normalizedOffset: 0,
            anchor: engine.track.railPoint(.left, index: car.sampleIndex), utility: 1)
        var weapon = BotWeaponPlan()
        let input = weapon.apply(to: .idle(tick: engine.state.tick), route: route,
            context: CloseRacingFixtures.context(engine))
        #expect(!input.rope)
        #expect(input.torque != 0)
    }
    @Test func laserAndLassoActuallySpawn() {
        // 0.0 is a laser window for car 1. 6.0 is window 5: a lasso it
        // takes, and one of the windows aimed dead on (1.2 is a lasso it
        // lets go).
        for attackTime in [0.0, 6.0] {
            var engine = CloseRacingFixtures.engine()
            CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0.5)
            CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.65, speed: 0.5)
            engine.state.elapsed = attackTime
            var weapon = BotWeaponPlan()
            var laser = false, rope = false
            for _ in 0..<80 {
                let input = weapon.apply(to: .idle(tick: engine.state.tick), route: nil,
                    context: CloseRacingFixtures.context(engine))
                engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
                for event in engine.lastEvents {
                    if case .boltFired = event { laser = true }
                    if case .ropeCast(_, .car, _, _) = event { rope = true }
                }
            }
            #expect(attackTime == 0 ? laser : rope)
        }
    }
    @Test func twoBoltsInFiveGoWide() {
        var engine = CloseRacingFixtures.engine()
        var weapon = BotWeaponPlan()
        var wide = 0
        for shot in 0 ..< 10 {
            CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0.5)
            CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.65, speed: 0.5)
            engine.state.elapsed = 2.2 * Double(shot)
            var fired = false
            for _ in 0 ..< 20 where !fired {
                let input = weapon.apply(to: .idle(tick: engine.state.tick), route: nil,
                    context: CloseRacingFixtures.context(engine))
                engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
                fired = input.fire
            }
            #expect(fired)
            let gap = engine.state.cars[0].position - engine.state.cars[1].position
            let off = atan2(gap.y, gap.x) - engine.state.cars[1].heading
            if abs(atan2(sin(off), cos(off))) > 0.1 { wide += 1 }
        }
        #expect(wide == 4, "wide \(wide)")
    }
    @Test func mostShipLassosMiss() {
        var chances = 0
        var caught = 0
        for window in 0 ..< 20 {
            guard (window + 1) % 2 == 0 else { continue }
            if (window / 2 + 1) % 5 < 2 { continue }
            chances += 1
            var engine = CloseRacingFixtures.engine()
            CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0.5)
            CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.65, speed: 0.5)
            engine.state.elapsed = (Double(window) + 0.5) * 1.1
            var weapon = BotWeaponPlan()
            for _ in 0 ..< 90 {
                let input = weapon.apply(to: .idle(tick: engine.state.tick), route: nil,
                    context: CloseRacingFixtures.context(engine))
                engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
                if engine.state.ropes.contains(where: { rope in
                    guard rope.owner == 1, case .car = rope.target else { return false }
                    return true
                }) {
                    caught += 1
                    break
                }
            }
        }
        #expect(chances >= 6)
        #expect(caught >= 1, "a dead-on window never connected")
        #expect(caught * 3 <= chances, "caught \(caught) of \(chances)")
    }
    @Test func aPassedUpLassoFiresNothing() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0.5)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.65, speed: 0.5)
        engine.state.elapsed = 1.2
        var weapon = BotWeaponPlan()
        var fired = false
        for _ in 0..<80 {
            let input = weapon.apply(to: .idle(tick: engine.state.tick), route: nil,
                context: CloseRacingFixtures.context(engine))
            fired = fired || input.fire || input.rope
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
        }
        #expect(!fired)
    }
    @Test func gapIgnoresLappedAndEliminatedRacers() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: 1)
        CloseRacingFixtures.place(&engine, car: 0, arc: 3)
        #expect(abs((BotCatchUp.gap(context: CloseRacingFixtures.context(engine), referenceSpeed: 1) ?? 0) - 2) < 1e-9)
        engine.state.cars[0].lapsCompleted = 1
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine), referenceSpeed: 1) == nil)
        engine.state.cars[0].lapsCompleted = 0
        engine.state.cars[0].wrecked = true
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine), referenceSpeed: 1) == nil)
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine), referenceSpeed: 0) == nil)
    }
    @Test func explicitInputsBypassBots() {
        var one = CloseRacingFixtures.engine(pilots: 1)
        var two = CloseRacingFixtures.engine(pilots: 2)
        for _ in 0..<400 {
            let inputs = [0: PlayerInput.idle(tick: one.state.tick), 1: PlayerInput(tick: one.state.tick, torque: 0.3, thrust: true)]
            one.step(inputs: inputs); two.step(inputs: inputs)
        }
        #expect(one.state == two.state)
    }
    @Test func driverResetsAssistanceAfterImpact() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 1)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 5, speed: 1)
        var driver = BotDriver(seed: 1)
        for tick in 1...180 {
            engine.state.tick = UInt64(tick); engine.state.elapsed = Double(tick) / 120
            _ = driver.decide(CloseRacingFixtures.context(engine))
        }
        #expect(driver.assistance > 0 && driver.assistance <= 0.03)
        driver.noteImpact(at: engine.state.elapsed)
        _ = driver.decide(CloseRacingFixtures.context(engine))
        #expect(driver.assistance == 0)
        driver.reset()
        #expect(driver.route == nil && driver.assistance == 0)
    }
}
