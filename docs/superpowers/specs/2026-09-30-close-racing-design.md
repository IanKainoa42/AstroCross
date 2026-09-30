# Sustained close racing

Status: proposed written design, awaiting user review before implementation planning.

## Intent and agreed boundaries

Make contesting positions the experience for a majority of an ordinary race. Nearby racers should offer readable gaps, different lines, and opportunities to attack or defend. Good driving earns an advantage; mistakes still cost time and positions. Constant proximity is not guaranteed.

All bots start with equal base pace and physical capabilities. They may prefer different tactics, but every bot can use every available technique: thrust, reverse thrust, passing lines, berms, ruts, slope-assisted routes, kickers, lasers, ship lassos, and wall swings. Preferences are not capability restrictions.

Preserve the slippery handling. Preserve current human lasso controls, wall pull, lifetime, and detachment conditions. The discussion of tap-to-fire, fixed-length ropes, reeling, and new release controls is superseded by the user's instruction to keep the wall swing and detachment as they are. Wall swings against slopes and around corners are use cases for bot driving, not authorization to redesign rope physics.

No extra racers, new buttons, new weapons, track edits, global friction changes, or release/upload are included. Existing Crash Out remains available; ordinary contact should be more predictable without making all contact harmless.

## Current implementation findings

- `TrackEngine.pace(forCar:base:)` reduces pace by 3.5 percent of base per grid slot. This is a pace parameter, not a measured speed difference; cornering and top-speed caps affect the result.
- `paceCommand` follows a geometry-based inside line with lane bias and reactive traffic avoidance. It does not explicitly choose a wall swing or evaluate a berm as a tactical route.
- Autopilot weapon checks use a fixed tick schedule. It checks a full-range rope cast but sends a brief button pulse through the charge-on-release control path; intended reach and actual charged reach need to agree.
- Ship elimination uses total relative speed multiplied by an incidence-angle curve shared with rail handling. Collision impulse instead uses normal closing speed. These different measures can make severity difficult to read.
- Reverse thrust acts opposite the nose, not opposite travel. Wall ropes pull toward an anchor and expire after the configured lifetime (currently 1.25 seconds by default), or break under existing geometric conditions.
- The app tuning snapshot defaults to ten rivals and Crash Out on. Engine constructor defaults differ; verification must use actual app tuning as well as core fixtures.

## Proposed architecture

Keep physics and race authority in `TrackEngine`. Extract bot decision-making into focused core types rather than adding more unrelated logic to the engine. A bot controller consumes an immutable view of track geometry, deformation, rut state, nearby traffic, race progress, configuration, and its own tactical state. It returns ordinary `PlayerInput` plus updated private tactical state.

Suggested modules are `BotDriver.swift` (controller and persistent maneuver state), `BotRoutePlanner.swift` (candidate lines and evaluation), and `BotTactics.swift` (preferences, weapons, and bounded catch-up). Exact file divisions can be adjusted in the implementation plan without changing these responsibilities. Existing `paceCommand` remains a baseline/fallback and compatibility surface for tests and callers.

Only the authoritative simulation chooses bot inputs, including in online races. Guests receive existing authoritative movement and rope/weapon state. Human inputs and physics receive no catch-up assistance. Bot state does not require a new network payload; verify current authority and replay paths before integration. Reset tactical state on a new grid and clear it for finished or wrecked racers.

## Equal capability with varied choices

Remove slot-dependent base pace. Give each bot stable, deterministic preference weights for clean lines, outside passes, berm/rut routes, wall swings, and weapon opportunities. Every tactic has nonzero availability for every profile. Opportunity and safety outweigh preference.

Evaluate a small bounded set of candidate paths over a short forward horizon. Score predicted progress, clearance, required steering/braking, slope forces, useful berm/rut contact, and collision exposure. Commit briefly to a maneuver to avoid left-right oscillation; abandon it when blocked or unsafe. Re-evaluate at a lower cadence than physics and stagger bots to bound frame cost.

Wall swings are deliberate maneuvers: select a reachable useful anchor, account for charging time and heading at release, predict the existing pull under current slope forces, and cast only when the swing has an exit corridor. Use the actual charged cast result, not an assumed full-range hit. Do not cast merely because a wall is available. Honor current automatic detachment exactly.

Lasers and ship lassos are selected for passing or disrupting a relevant competitor with a valid line of sight. Use existing cooldowns, recoil, charge, and input transitions. Preferences alter how often an opportunity wins selection, not range, strength, or cooldown. If a candidate becomes invalid, continue with safe driving rather than forcing the maneuver.

## Very subtle catch-up

First evaluate equal pace and route improvements without catch-up. Then permit a bot trailing the nearest active racer ahead on the same lap to increase its requested pace by at most 3 percent. Initial proposed tuning: ramp from zero at a two-second estimated gap to the cap at five seconds, with smoothing and a two-second delay after a major impact. Use along-track race progress, not screen distance or proximity across crossings.

This changes driving intent only: no extra engine power, teleportation, human slowdown, leader slowdown, or recovery of eliminated racers. Disable the adjustment for close combat, invalid gap estimates, and finished/wrecked targets. A saturated pace request may provide no help; measure that honestly instead of bypassing physics. The numerical values are starting parameters to validate within these bounds, not evidence of effectiveness.

## Predictable contact

Use nonnegative normal closing speed as the common ship-contact severity measure for impact reporting, damage, and Crash Out thresholds. Tangential motion alone must not turn a scrape into a fatal collision. Keep the existing physical impulse and separation initially. Preserve severe head-on, rear-end, and crossing impacts as possible eliminations.

Decouple ship severity from the rail-glance angle setting. Preserve existing wall, berm, and kicker behavior in this first pass. Test ship-to-ship contact followed by a wall strike explicitly: a nonfatal bump must not be reported as the cause when the subsequent wall strike causes elimination. Verify visible impact feedback against the actual fatal event. Existing custom thresholds remain respected; do not silently reset saved tuning.

## Verification and acceptance

Use behavior tests covering equal base pace, stable preferences, every profile selecting every tactic in suitable fixtures, invalid-candidate fallback, bot rope charging/release, deliberate wall anchors under lateral slopes, weapon line of sight, and catch-up caps/exclusions. Preserve human rope force, lifetime, break, recoil, and input regression tests.

Sweep contact orientations and speeds: parallel rubbing and low closing-speed bumps survive; sufficiently severe direct impacts eliminate; translating both ships by the same velocity does not change severity; separating overlaps do not become fatal. Verify event severity and online authoritative results agree. Run existing core race, rail, obstacle, and client-prediction tests relevant to these changes, then the core suite.

Compare repeatable baseline and revised races using app defaults on an oval, a tight track, a crossover, and a slope/berm/kicker fixture. Measure finishes, eliminations, longest isolation interval, tactics successfully executed, and time near a same-lap competitor. Define nearby as an absolute unwrapped along-track time gap of at most 1.5 seconds, using a shared smoothed reference speed; require compatible track levels. Exclude countdown, the first five seconds, and post-finish/wreck time. The initial target is over 50 percent nearby time in representative clean races, with per-track results rather than only a pooled average.

Automation provides comparisons, not proof of enjoyable human competition. Build, install, launch, and inspect the app; play representative races to confirm readable contact and recognizable tactics. Physical multiplayer acceptance requires a real multi-device session and must be reported separately from core/simulator evidence. Do not claim it verified from code alone.

## Delivery boundaries

Implement in an isolated checkout because the current main checkout contains unrelated app edits, archives, and generated files. Preserve all existing work and exclude credentials and build artifacts. After approved planning, deliver verified source changes to main and synchronize the remote as requested by the repository instructions; do not sweep unrelated edits into that delivery.

The next stage after approval of this file is a written implementation plan with ordered changes, checks, and execution choice. No product code has been changed for this design.
