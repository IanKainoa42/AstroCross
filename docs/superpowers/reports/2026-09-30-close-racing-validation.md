# Close-racing validation (2026-09-30)

## Result

The authoritative race engine now gives rivals equal base pace, short committed route choices, traffic yielding, bounded delayed catch-up, and charged tactical weapon use. Ship contact severity follows closing speed. New-race ship crash-out defaults to 3.75; saved user settings remain authoritative. Existing human controls, rope physics, and online wire state were not changed for these tactics.

## Reproducible race sample

`ASTRO_EVALUATE=1 /usr/bin/xcrun swift test -c release --filter CloseRacingEvaluationTests` runs two laps, one pace-driven human seat and ten rivals on each track. `nearShare` is the share of active-car samples after five seconds that have an active, same-lap, same-level rival within 1.5 seconds of track distance at the field's smoothed speed. `majority` counts cars meeting that criterion for at least half of their eligible samples. The comparison uses main at `c291ab0`, including its new grid and launch behavior.

| Track | Main nearShare | New nearShare | Main majority | New majority | Main finishes | New finishes |
|---|---:|---:|---:|---:|---:|---:|
| Oval | 0.96 | 1.00 | 11/11 | 11/11 | 10/11 | 8/11 |
| Bristler | 0.93 | 0.99 | 9/11 | 9/11 | 5/11 | 9/11 |
| Crossover | 0.90 | 0.90 | 11/11 | 9/11 | 7/11 | 7/11 |
| Sloped oval | 0.94 | 0.96 | 10/11 | 9/11 | 5/11 | 8/11 |

All four new runs fired lasers, cast ship lassos, and cast wall ropes. Fatal ship contacts still occur at measured closing speeds around 4.2–5.3 on these runs; ordinary contact below the new threshold need not end a race. The oval loses two more racers than main, and crossover proximity does not improve. These are single deterministic simulations, and `nearShare` omits already wrecked/finished cars. It is a development proxy, not proof that a player feels contested for most of a live race. A real-device playtest and online human race remain necessary to judge feel and frame pacing.

## Verification

- Focused bot, contact, island, finish-state, and tuning tests passed. The full release suite ran 271 tests with 27 issues, versus 246 tests with 28 issues on the same main commit; no new issue lines appeared. Existing failures include legacy physics, prediction, packet-budget, and leaderboard assertions.
- Release iPhone 18 Pro simulator build, install, and launch succeeded; the race screen rendered with moving race state. The simulator-only track preference used for verification was restored afterward. No physical-device or live multiplayer session was tested.
- Route forecasts share the live wall-rope hold and impulse rules, including range, clearance, break, and lifetime. Invalid charges release through the normal input path at a clear aim when available, or the least-risk reachable cast at the 0.5-second deadline.

## Follow-up measurement

Repeat this sample across launch seeds and longer authored tracks, then play multiple complete races on a physical iPhone. Track time spent with a reachable rival, survivorship, bot weapon outcomes, and per-frame planning cost together; tune the oval and crossover only after those observations.
