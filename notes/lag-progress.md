# Lag PR progress
Worktree /Users/ianrichardson/Projects/.tf/WARBLE-lag, branch feat/lag-compensation, stacked on feat/local-slowmo-average (8cdc276).
- Code written (uncommitted): estimator spike cap, ShipPredictor.correctionTuning/tuneCorrection, hard-snap easing, RaceSmoothing.baseDelay, host rewind (TrackEngine.pilotRewind/carTrail/rewindTicks, flyBolts), TrackSession wiring
- Tests: WARBLECoreTests/LagCompensationTests.swift (not run yet; B's full suite is running, don't overlap)
- docs/lag-audit.md written
- TODO: run focused tests after B's full run finishes (/tmp/wsb-tests.status), fix, commit, full suite (/tmp/wlg-tests.log), iOS build, PR stacked on B.

## 7 Dec 12:57 AM PT — beam/rope rewind + per-guest shared delay
- field(seenBy:)/rewind(of:) on the engine; castRope and fireWeapons use them. PeerLatency.slowest; host sharedDelayLink at GO and mid-race adjust.
- Tests added in LagCompensationTests. Audit updated.
