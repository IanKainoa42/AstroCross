# Sustained Close Racing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make nearby, contested racing last for most of a representative race while preserving earned advantages, slippery handling, and existing human lasso behavior.

**Architecture:** Keep authoritative physics in TrackEngine and put persistent bot decisions, route evaluation, and tactics in separate core files. Bots produce ordinary PlayerInput and use the same physics, charge times, cooldowns, and weapons as humans. Ship-contact severity becomes consistent with the normal closing speed already used by collision response.

**Tech Stack:** Swift 6, Swift Testing, WARBLECore Swift package, SpriteKit iOS application, Xcode/XcodeGen, existing Game Center authoritative simulation.

**Spec:** `docs/superpowers/specs/2026-09-30-close-racing-design.md`

## Global Constraints

- All bots start with equal base pace and physical capabilities.
- Every bot can use every available technique; preferences are not capability restrictions.
- Preserve current human lasso controls, wall pull, lifetime, and detachment conditions.
- No extra racers, new buttons, new weapons, track edits, global friction changes, or release/upload are included.
- Catch-up changes requested bot pace only, at most 3 percent; no leader slowdown, extra power, teleportation, or assistance to human inputs.
- Existing custom thresholds remain respected; do not silently reset saved tuning.
- Use an isolated checkout; preserve unrelated app edits, archives, generated files, and credentials.
- Physical multiplayer acceptance requires a real multi-device session and must be reported separately from core/simulator evidence.
- Target nearby time is over 50 percent in representative clean races; report individual tracks, failed targets, and measured limitations.

## Review Focus

1. Lap-line wrap and bridge crossings must not create fake nearby rivals or catch-up targets (Tasks 5 and 7).
2. A human seat with a temporarily missing input must not acquire persistent racing assistance; post-finish autopilot stays passive (Tasks 2 and 6).
3. Rope charge continues while a plan changes or is invalidated; abandoning charge must not accidentally fire at an unintended wall (Task 4).
4. Live configuration changes, very low speed, nonfinite geometry results, and a changing deformed wall must fall back safely (Tasks 3–5).
5. A safe ship bump followed by a lethal wall strike must report the actual fatal event and remain consistent online (Tasks 1 and 6).

## File map and execution order

- Modify `WARBLECore/TrackEngine.swift`: contact severity, equal pace, bot input integration, narrowly scoped steering target hook. Preserve public baseline controller behavior when new optional arguments are absent.
- Create `WARBLECore/ShipContactSeverity.swift`: pure severity function, independent of wall-glance tuning.
- Create `WARBLECore/BotDriver.swift`: shared internal bot types, persistent controller state, route commitment and safe fallback.
- Create `WARBLECore/BotRoutePlanner.swift`: candidate construction and short bounded evaluation using existing physics.
- Create `WARBLECore/BotTactics.swift`: stable preference profiles, weapon input state machine, catch-up calculation.
- Create `WARBLECoreTests/CloseRacingFixtures.swift`: deterministic fixtures shared by the new test suites.
- Create `WARBLECoreTests/ShipContactSeverityTests.swift`, `BotDriverTests.swift`, `BotRoutePlannerTests.swift`, `BotTacticsTests.swift`, `CloseRacingEvaluationTests.swift`.
- Modify `WARBLECoreTests/TrackTests.swift`, `OnlineRaceTests.swift`, and `ClientPredictionTests.swift` only for integration regressions or assertions whose old behavior intentionally changes.
- Regenerate `WARBLE.xcodeproj/project.pbxproj` from existing `project.yml` only if needed to include new source files. No unrelated project configuration changes.
- Create `docs/superpowers/reports/2026-09-30-close-racing-validation.md`: baseline, revised measurements, visual evidence, limitations.

The collision milestone (Task 1) and bot milestone (Tasks 2–5) are independently testable. Integrate them together in Task 6 and evaluate the combined racing experience in Task 7. Do not start a second implementation concurrently in the dirty main checkout.

## Task 1: Consistent ship-contact severity

**Files:** create `ShipContactSeverity.swift` and `ShipContactSeverityTests.swift`; modify `TrackEngine.swift` contact resolution and existing contact expectations in `TrackTests.swift`.

**Interface:** `ShipContactSeverity.speed(relativeVelocity: SIMD2<Double>, normal: SIMD2<Double>) -> Double`. The caller supplies its existing unit contact normal.

- [ ] Establish an isolated checkout using the using-git-worktrees skill. Inspect artifacts first, then create a branch from the approved design/plan revision; do not copy uncommitted main changes. Read `git status --short -uall`, record starting SHA, available Xcode path, and `swift --version`.
- [ ] Capture a baseline from existing focused race/contact tests before changing behavior. Run `swift test --filter CrashOut` after identifying the actual suite names with `rg -n '@Suite|struct .*Tests' WARBLECoreTests/TrackTests.swift`; use matching names rather than accepting a zero-test run.
- [ ] Add these pure-function tests, then run `swift test --filter ShipContactSeverityTests` and confirm a missing-symbol failure:

```swift
import Testing
import simd
@testable import WARBLECore

struct ShipContactSeverityTests {
    @Test func scrapeUsesClosingComponent() {
        #expect(ShipContactSeverity.speed(
            relativeVelocity: SIMD2(0.1, 8), normal: SIMD2(1, 0)) == 0.1)
    }
    @Test func separatingOverlapIsHarmless() {
        #expect(ShipContactSeverity.speed(
            relativeVelocity: SIMD2(-2, 0), normal: SIMD2(1, 0)) == 0)
    }
    @Test func sharedVelocityDoesNotChangeSeverity() {
        let a = SIMD2(2.0, 1), b = SIMD2(-1.0, 3), shift = SIMD2(4.0, -2)
        let n = SIMD2(1.0, 0)
        #expect(ShipContactSeverity.speed(relativeVelocity: a-b, normal: n)
            == ShipContactSeverity.speed(relativeVelocity: (a+shift)-(b+shift), normal: n))
    }
}
```

- [ ] Implement the measure, use it for impact share, damage, and elimination, and retain current separation/impulse logic:

```swift
enum ShipContactSeverity {
    static func speed(relativeVelocity: SIMD2<Double>, normal: SIMD2<Double>) -> Double {
        max(0, simd_dot(relativeVelocity, normal))
    }
}
// resolveShipContacts:
let effectiveCrashSpeed = ShipContactSeverity.speed(relativeVelocity: relativeVelocity, normal: normal)
```

- [ ] Extend the existing `meeting` contact fixtures in `TrackTests.swift` with a parameterized angle/speed sweep. Check just-below/at/above configured thresholds; preserve strict `>` elimination semantics. Add translation-invariant, bridge-separated, and wall-follow-up event cases using existing `place` helpers. Do not weaken old tests merely to obtain green results: document assertions intentionally changed from the old angle curve.
- [ ] Run new severity and existing contact/rail suites, inspect nonzero test counts, then commit only this milestone's files with `fix: make ship contact severity follow closing speed`.

## Task 2: Equal pace and a stateful bot controller boundary

**Files:** `TrackEngine.swift`, new `BotDriver.swift`, `BotTactics.swift`, `BotDriverTests.swift`, and `CloseRacingFixtures.swift`.

**Interfaces:** define these internal types before later tasks consume them:

```swift
enum BotManeuver: Int, CaseIterable, Sendable {
    case cleanLine, passLeft, passRight, bermLeft, bermRight, rut, wallSwing, laser, shipLasso
}
struct BotContext {
    let track: TrackGeometry
    let configuration: TrackConfiguration
    let state: TrackState
    let carIndex: Int
    let weaponCooldownTicks: Int
    let ropeChargeTicks: Int
    let refireReady: Bool
}
struct BotDecision {
    var input: PlayerInput
    var maneuver: BotManeuver
}
struct BotPreferences: Sendable {
    let seed: Int
    func weight(for maneuver: BotManeuver) -> Double {
        let bucket = ((seed % 11) * 7 + maneuver.rawValue * 3) % 11
        return 0.9 + Double(bucket) * 0.02
    }
}
```

`BotDriver` is an internal value type with `init(seed: Int)`, `mutating func decide(_ context: BotContext) -> BotDecision`, and `mutating func reset()`. Its state owns selected route, commitment end tick, next planning tick, weapon phase, smoothed assistance, and last major-impact tick. No state is added to `CarState` or network payloads.

- [ ] Add equal-pace and preference-accessibility tests and run them to confirm failure:

```swift
@Test func allRivalsStartEqual() {
    for index in 1...TrackEngine.maximumRivals {
        #expect(TrackEngine.pace(forCar: index, base: 3.0) == 3.0)
    }
}
@Test func everyStyleAllowsEveryTactic() {
    for seed in 0..<11 {
        for maneuver in BotManeuver.allCases {
            #expect(BotPreferences(seed: seed).weight(for: maneuver) > 0)
        }
    }
}
```

- [ ] Return base pace for every slot. Implement `BotDriver.decide` initially as a wrapper around unchanged `TrackEngine.paceCommand`, with no weapon pulses or assistance. Build shared fixtures using `TrackCatalog.templates`, `TrackTuningSnapshot.defaults`, and explicitly initialized `CarState`/`TrackState`; never depend on mutable saved user tracks.
- [ ] Add a driver array and recorded human-seat count to TrackEngine. Gather bot decisions with an explicit loop using one pre-integration state snapshot; avoid mutating captured `self` in the existing `.map`. Honor explicit input overrides first. Missing human input uses the existing baseline fallback, without tactical weapons or catch-up; finished racers use baseline coasting autopilot and wrecked racers return idle. Expose trigger values to the controller through BotContext without allowing it to mutate trigger state directly.
- [ ] Add deterministic repeated-run, new-grid reset, override precedence, missing-human-input, finish, and wreck tests. Run `swift test --filter BotDriverTests`, then existing online and prediction suites. Commit `feat: give rivals equal pace and persistent driving state`.

## Task 3: Readable route choices using the existing physics

**Files:** `BotRoutePlanner.swift`, `BotDriver.swift`, a narrow `paceCommand` extension in `TrackEngine.swift`, `BotRoutePlannerTests.swift`, fixture additions.

**Interfaces:**

```swift
struct BotRoute {
    var maneuver: BotManeuver
    var normalizedOffset: Double
    var anchor: SIMD2<Double>?
    var utility: Double
}
enum BotRoutePlanner {
    static func candidates(_ context: BotContext) -> [BotRoute]
    static func choose(_ routes: [BotRoute], preferences: BotPreferences) -> BotRoute?
}
```

Extend `paceCommand` with trailing defaulted `targetOffset: Double? = nil`; when supplied, this is a normalized lateral target clamped to safe road room. Preserve its existing default path exactly. Candidate evaluation requests normal controller inputs and uses existing `stepShip` for independent short forecasts, with fixed current deformation/rut snapshots. Advance forecasts at the configured physics timestep; sample no more than 0.6 seconds per candidate and eight candidates per planning pass. Apply predicted traffic positions conservatively without cloning an entire race.

- [ ] Add a pure selection test before implementation:

```swift
@Test func preferenceCannotChooseAnInvalidRoute() {
    let routes = [
        BotRoute(maneuver: .bermLeft, normalizedOffset: 0.8, anchor: nil, utility: -.infinity),
        BotRoute(maneuver: .passRight, normalizedOffset: -0.5, anchor: nil, utility: 1)
    ]
    #expect(BotRoutePlanner.choose(routes, preferences: BotPreferences(seed: 2))?.maneuver == .passRight)
}
```

- [ ] Generate clean-line, left/right pass, available left/right berm, strongest useful rut, and at most two wall-anchor candidates. Read `berm`, `centerBerm`, `centerOffset`, `slopeVector`, rut channels, widths, blocks, and track levels through existing geometry APIs. Inside berms map to the appropriate berm-side route with the painted center offset; do not discard them because they are not at the rail.
- [ ] Reject candidates whose forecast is nonfinite, exits legal track clearance, encounters a blocked level-compatible corridor, or predicts a fatal impact. Score remaining candidates by normalized forward progress minus predicted contact/steering cost, plus a small bounded preference bonus. Use slope/berm/rut effects from physical forecasts rather than simply awarding a bonus for terrain labels. Kicker/slope routes may win when their existing physics produce a safe, useful exit; do not add jump controls.

```swift
static func choose(_ routes: [BotRoute], preferences: BotPreferences) -> BotRoute? {
    routes.filter { $0.utility.isFinite }.max {
        $0.utility + (preferences.weight(for: $0.maneuver) - 1) * 0.1
          < $1.utility + (preferences.weight(for: $1.maneuver) - 1) * 0.1
    }
}
```

- [ ] Stagger planning by `(tick + UInt64(carIndex * 2)) % 12`, adjusting cadence from seconds if stepDuration differs from 1/120. Hold a safe route for 0.35 seconds unless blocked or another route has a material utility advantage. Revalidate the immediate corridor each tick. Fall back to baseline steering when no route is valid.
- [ ] Add executable terrain/traffic fixtures: left blocked/right open, narrowed lane, berm useful versus unsafe, rut direction mismatch, slope-assisted kicker with clear/blocked exit, bridge crossing, deformation invalidating a committed path, zero velocity, and configuration changes. For every preference seed, force a uniquely safe opportunity for each nonweapon maneuver and assert selection and useful progress. Confirm bounded candidate/forecast counts, finite inputs, and no left-right oscillation in stable traffic.
- [ ] Run `swift test --filter BotRoutePlannerTests` plus rail/obstacle tests, then commit `feat: let rivals choose passing and terrain routes`.

## Task 4: Deliberate weapons and wall swings

**Files:** `BotTactics.swift`, `BotDriver.swift`, `BotRoutePlanner.swift`, `BotTacticsTests.swift`, shared fixtures. Do not change human control or rope physics.

**Interfaces:**

```swift
enum BotWeaponPhase: Sendable {
    case ready
    case charging(target: RopeTarget, requiredTicks: Int)
    case awaitingAttachment
    case recovering(until: UInt64)
}
struct BotWeaponPlan {
    var phase: BotWeaponPhase = .ready
    mutating func apply(to input: PlayerInput, route: BotRoute?, context: BotContext) -> PlayerInput
}
```

Before declaring Sendable, verify existing `RopeTarget` conformance; preserve its representation and add no wire fields. Weapon state must use actual trigger charge/cooldown values, not maintain a second conflicting cooldown clock.

- [ ] Add failing engine-driven tests demonstrating that a wall anchor beyond tap range requires multiple held rope ticks and a release, and that scheduled one-tick pulses cannot stand in for a charged cast. Test every preference seed in isolated laser, ship-lasso, and wall-swing opportunities. Tests must assert actual emitted bolts/ropes and resulting motion, not only a chosen enum.
- [ ] Compute required charge from reachable distance and existing `ropeRange`/`ropeChargeSeconds`. Aim using bounded ordinary torque during approach and charging. At each stage inspect `TrackEngine.castRope` on the forecast state with the actual planned charge. A wall swing must reach its intended wall rather than capture an intervening ship.

```swift
let charge = min(1.0, max(0.2, distance / context.configuration.ropeRange))
let requiredTicks = Int(ceil(charge * context.configuration.ropeChargeSeconds
                            / context.configuration.stepDuration))
// Hold ordinary rope input until actual trigger charge reaches requiredTicks.
// Then emit rope=false for the release tick and observe the resulting rope.
```

- [ ] Evaluate wall-swing forecasts using the existing wall pull, lifetime, clearance, and break conditions. If sharing a pure wall-rope forecast helper with physics is necessary, extract the existing math without changing results and pin it with exact regression tests. Never substitute fixed-length rope behavior.
- [ ] Preserve charge transitions when a route becomes invalid: while charging, steer toward a verified clear no-target release corridor when possible, then release and recover. Allow at most 0.5 seconds of safe aim adjustment after invalidation. If no clear corridor exists by then, release along the least-risk reachable heading evaluated with the actual charged cast; the normal rope may catch and the normal physics consequences remain. Do not fake cancellation, reset a human-accessible charge behind the scenes, or hold forever. Add obstructed-release and moving-target tests that assert bounded recovery and actual rope outcomes, including an unavoidable unintended catch.
- [ ] Fire lasers only on valid same-level line of sight when the shot creates a plausible contesting opportunity. Use press/release transitions and existing cooldowns. Prioritize safe driving over weapons; forbid weapon actions when finished/wrecked. Do not copy stale comments claiming bolt recoil where configuration sets it to zero.
- [ ] Run `swift test --filter BotTacticsTests`, existing rope/weapon tests, and wall-swing regression fixtures for lifetime, force, recoil, range and detachment. Commit `feat: teach rivals tactical weapons and wall swings`.

## Task 5: Bounded, delayed catch-up

**Files:** `BotTactics.swift`, `BotDriver.swift`, `BotTacticsTests.swift`.

**Interfaces:** `BotCatchUp.request(gapSeconds: Double?, secondsSinceImpact: Double) -> Double` returns extra pace fraction in 0...0.03. `BotDriver` smooths that request and applies it only to bot requested pace.

- [ ] Write and run failing pure-function tests:

```swift
@Test func catchUpIsSmallAndDelayed() {
    #expect(BotCatchUp.request(gapSeconds: nil, secondsSinceImpact: 10) == 0)
    #expect(BotCatchUp.request(gapSeconds: 1.9, secondsSinceImpact: 10) == 0)
    #expect(BotCatchUp.request(gapSeconds: 8, secondsSinceImpact: 1) == 0)
    #expect(BotCatchUp.request(gapSeconds: 8, secondsSinceImpact: 10) == 0.03)
    #expect(BotCatchUp.request(gapSeconds: .nan, secondsSinceImpact: 10) == 0)
}
```

- [ ] Implement the request:

```swift
enum BotCatchUp {
    static func request(gapSeconds: Double?, secondsSinceImpact: Double) -> Double {
        guard let gap = gapSeconds, gap.isFinite, secondsSinceImpact >= 2 else { return 0 }
        return 0.03 * min(1, max(0, (gap - 2) / 3))
    }
}
```

- [ ] Find the nearest active racer ahead using positive unwrapped lapProgress distance; require equal lapsCompleted and compatible levels. Estimate seconds with a shared smoothed active-field forward speed, returning no estimate when stationary or invalid. Do not wrap a distant lap into a short gap. Close battle, no target, new impact, or inactive racers reset assistance immediately to zero; otherwise ramp it with a 0.75-second exponential time constant.
- [ ] Record major impact time from actual impact events with share >= 0.5, including rail impacts. Apply `basePace * (1 + assistance)` only to bots. Add an internal testing switch defaulting on to compare assistance on/off; it is not a new persisted user setting or protocol field.
- [ ] Test threshold interpolation, maximum cap, smoothing, lap-line eligibility, different laps, bridge levels, target finishes/wrecks, human overrides, major-impact delay, and stationary field. Compare measured speed under saturated pace requests and explicitly retain zero benefit if physical caps make the nudge ineffective.
- [ ] Run tactics/driver tests and commit `feat: add restrained bot catch-up without physics advantages`.

## Task 6: Authoritative integration and regression verification

**Files:** `TrackEngine.swift`, `OnlineRaceTests.swift`, `ClientPredictionTests.swift`, existing engine fixtures; project source registration if required.

**Interfaces consumed:** `BotDriver.decide(_:)`, existing `TrackEngine.step(inputs:)`, existing snapshot encoding and guest prediction. No new network interface.

- [ ] Add integration tests for mixed human/bot seats and explicit per-tick human inputs, authoritative repeatability, current snapshot round trips, and untouched human flight/rope trajectories. Capture existing expected trajectories from baseline before swapping controllers rather than generating expectations from the modified code.
- [ ] Verify the actual host path owns bot decisions and the guest does not independently run tactical bots. Exercise a nonfatal ship bump followed by a fatal wall strike and compare decoded authoritative event severity and wreck state.
- [ ] Run the focused suites followed by `swift test`. Record command, toolchain, test count, failures, and runtime. If the known long-running suite stalls, bound the process, identify the specific test, and report the full-suite gate unverified; passing focused tests does not turn it into a full pass.
- [ ] Check `xcodegen --help` before regeneration and regenerate from `project.yml` only as needed. Review the generated diff for source additions and reject unrelated version/signing changes.
- [ ] Commit reviewed integration changes with `test: verify close-racing authority and human handling regressions`.

## Task 7: Measure, play, review, and synchronize

**Files:** `CloseRacingEvaluationTests.swift`, `CloseRacingFixtures.swift`, validation report; bounded tuning adjustments in bot files if evidence requires them.

**Interfaces:** test-only `CloseRacingMetrics` consumes TrackState, TrackGeometry and timestep; emits nearby fraction, longest isolation, finishes, eliminations, selected/executed maneuvers, and simulation wall time. Keep metrics outside shipping state.

- [ ] Build metric fixtures that distinguish a true close rival from a lapped ship and a crossing at another level. Use absolute unwrapped progress difference times track length divided by shared smoothed forward speed; require same lapsCompleted and level. Only count active racer time after five seconds, excluding countdown and post-finish/wreck. Track near time at <= 1.5 seconds and longest continuous interval outside that range.

```swift
// Per eligible racer and sample:
let distance = abs(other.lapProgress - car.lapProgress) * track.totalLength
let gapSeconds = distance / referenceSpeed
let nearby = other.lapsCompleted == car.lapsCompleted
    && track.sameLevel(car.sampleIndex, other.sampleIndex)
    && gapSeconds <= 1.5
// Aggregate per racer and per track; never hide eliminated racers by
// reporting only the survivors' nearby fractions.
```

- [ ] Run repeatable baseline and revised two-lap races with app defaults on stock oval, bristler, crossover, and a test-only slope/berm/kicker fixture. Use identical fixed human input recordings or baseline reference controllers across revisions; label automated proxies as such. Report equal-pace/controller improvements separately from catch-up on/off. Cap each simulation at 180 simulated seconds and report DNFs.
- [ ] Measure planner cost with ten rivals in a release build. Verify candidate/forecast bounds and report real-time factor and frame-time observations. Reduce forecast frequency or candidate duplication if needed; do not sacrifice physics correctness or introduce unchecked random decisions.
- [ ] Build the iOS app for an available simulator selected from live device inventory. Install, launch and inspect it at the actual app surface. Verify visible safe contact versus fatal impact, varied passing/terrain lines, actual lasers/ship lassos/wall swings, and preserved human sling behavior against slopes. Record simulator identifier, build SHA and screenshots/video paths. Do not claim user play acceptance from autonomous bot races.
- [ ] Write the validation report with per-track figures and limitations. The >50 percent nearby target must be reported as met or unmet, not assumed. If unmet, adjust only the approved route/pace knobs, rerun affected checks, and keep the 3 percent catch-up cap. Do not silently add stronger rubber-banding.
- [ ] Obtain a whole-branch review using the execution method chosen by the user. Resolve actionable findings and rerun affected tests. Keep real two-device multiplayer acceptance separately marked unverified unless actually performed.
- [ ] Inspect `git diff --check`, source-only change list and test evidence. Commit verified work. Fetch the remote, integrate the branch with latest main while preserving dirty main work, push main, and verify local/remote SHA agreement. Do not stash, reset, add, or commit another agent's unrelated changes. If main cannot be fast-forwarded safely in its dirty checkout, synchronize through a clean checkout and report the local checkout limitation precisely.
- [ ] Log the cross-agent-relevant completion to Truth Service and report what was built, tested, installed/launched/visually verified, synchronized, and what remains unverified. No App Store or TestFlight submission.

## Self-review and execution handoff

Spec coverage: intent/constraints are global; equal capability and preferences are Tasks 2–4; catch-up is Task 5; contact is Task 1; authority is Tasks 2/6; metrics, visual acceptance and delivery are Task 7. All five review-focus conditions have owning test steps. New interfaces are declared above their consumers; actual shared helper extraction must preserve baseline tests.

Recommended execution: Native, in this chat, with one whole-branch review. The route controller, charge state, and physics forecasts share tight interfaces; one implementer reduces coordination cost while tests provide intermediate gates. Alternative: subagent-driven execution with a fresh implementer and reviewer for each task.

Await user review of this written plan and selection of execution method before changing product code.
