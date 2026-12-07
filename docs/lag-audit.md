# Online lag handling: audit (6 Dec 2026)

Line numbers are on `main` plus PR "local slow-mo / average clock" (before the lag PR that follows this doc moves them a few lines).

## What exists

**Round-trip and jitter measurement**
- `RoundTripEstimator` (`WARBLECore/GuestClock.swift:6`): EMA weight 0.2 (`:8`), 180 ms bootstrap until the first ping (`:11`), jitter = standard deviation of the last 8 raw pings (`:13`, `:21`).
- Every board broadcasts one ping a second (`OnlineMatchTable.swift:717`, heartbeat loop ~`:300`); a pong answers it (`:1058`, `:1061`). One `pendingPing` slot per board.
- The estimate feeds: the guest's prediction lead (`GuestClock.lead`, `GuestClock.swift:64`, used `TrackSession.swift:1145`), the shared input delay when its policy is on (`SharedInputDelay`, default policy "0" = off, `SharedInputDelay.swift:38`; resolved at GO `OnlineMatchTable.swift:620`; walked mid-race `TrackSession.swift:1069`), and the transit used to place rivals (`TrackSession.swift:1237`).

**Prediction and reconciliation**
- A guest flies its own ship through the host's own per-ship step (`TrackEngine.stepShip`), keeps an input history, and on each snapshot rewinds to the host's copy and replays unacknowledged pads (`ClientPrediction.swift:296` `reconcile`). The host acknowledges the pad tick it has flown (`InputAcknowledger`).
- Leftover error is kept as an offset that decays at 12/s (`ClientPrediction.swift:238`, `decay` ~`:445`) and snaps past 0.3 units (`:239`, `applyCorrection` `:553`). A backlog of `snapReplayThreshold` (`:150`) steps hard-snaps (`:389`, `shouldHardSnap` `:497`).
- Guest clock: runs `RTT ticks + 4` ahead of the host (`GuestClock.swift:55-75`), jumps forward when behind by more than 6, creeps back one tick when ahead.

**Remote-ship interpolation delay** (`RaceSmoothing`, `OnlineRace.swift:451`)
- Already adaptive: draws the field 50 ms (`:493`) behind the host plus the worst lateness of the last 2.5 s (`:471`), rising 0.2 s per second (`:474`), falling 0.05 s per second (`:477`), capped at 250 ms (`:494`). The playhead is its own clock steered by at most 12% (`:577` `shown`); a 600 ms error resyncs (`:496`). Past the newest snapshot ships run on by velocity (up to 200 ms).

**Weapon and hit resolution**
- Host-authoritative. A guest's pads arrive stamped with the tick they were flown at, and the guest runs one one-way trip ahead, so a pad lands at the host about when the host reaches that tick (`GuestClock`). Bolts fly and hit on the host (`flyBolts`); a guest's beam and rope use the same rewind (`castRope` / `field(seenBy:)`): targets are tested where that guest saw them, using the same 30-tick trail and per-guest lead. The host's own casts stay in the present. A catch then holds and hauls in the present.

**Spike recovery**
- Playout delay grows on lateness (above). The guest's prediction clock jumps forward / creeps back. A stalled guest hard-snaps and clears history. Transit is slewed (`transitSlewPerSecond`) so one ping does not move every rival.

## Gaps found

1. **The host measured only one guest.** One pending ping slot: with several guests only the first pong was scored (`OnlineMatchTable.swift:1061`), so the host's RTT was the fastest guest's. Fixed in the average-clock PR (`PeerLatency`, per-sender).
2. **No lag-aware hit resolution** (above). Fixed in the lag PR (bolts, then beams and ropes).
3. **A single spike swung the estimate.** An 800 ms ping on a 50 ms link moved the EMA to 200 ms, which lengthens the guest's lead (and, with shared delay on, the delay) for ~10 s. Fixed in the lag PR (capped sample weight; raw sample still reaches the jitter window).
4. **Correction feel ignored the link.** Decay 12/s and a 0.3 snap distance at every RTT, so a 200 ms guest sees more, bigger, crisper corrections. Fixed in the lag PR (`correctionTuning`).
5. **A hard snap popped the ship** even when the error was small. Fixed in the lag PR (eased within 3x snap distance; still counted as a snap).
6. **Playout delay base was fixed at 50 ms** and learned a jittery link one stall at a time. Fixed in the lag PR (`baseDelay`: 50 ms + ping spread, capped 150 ms).
7. **Beam and rope casts now rewind** the same way as bolts (`field(seenBy:)`, same 30-tick trail and per-guest lead). A catch made on the rewound field then holds and hauls in the present.
8. **Shared delay covers the slowest seated guest** (`PeerLatency.slowest`, used at GO and mid-race auto adjust). Falls back to the first-pong estimate, then the bootstrap, before any guest has answered. Host-side rival smoothing still reads `roundTrip` (first pong / this board's own link), which is the right value for how this board draws the field.
9. **Not fixed (judgement calls, listed for later):**
   - Ping cadence is 1 Hz: a spike shorter than a second is invisible to the estimator, and a rising link takes several seconds to show. A faster ping during racing is a wire/traffic change.
   - The host cannot see a guest's actual playout delay; rewind assumes the 50 ms floor.
   - A guest's own screen cannot show a hit the host has not resolved yet (hit feedback is a round trip late).
