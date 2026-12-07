# Audio off the main thread — progress
Worktree /Users/ianrichardson/Projects/.tf/WARBLE-audio, branch perf/audio-off-main (from origin/main 27c44ae). Independent of PR #85 / B / lag.
- Code written (uncommitted): core AudioQueue (FramePhases.swift); SpatialAudioCenter.enqueue/stop + tone on the queue + resign/teardown via queue + gate; SoundBank scheduleCue/driveLoop/keepAlive/stopEverything via enqueue; volume/position now ride the queue for one-shots.
- Tests: BlockingCallTests (4 new). Not run yet (B's full suite running, don't overlap).
- SIM MISMATCH log line: NOT easy. sim version doesn't ride the wire (OnlineVersions doc; WireEnvelope carries format only, OnlineMatchTable.turnAway only knows the peer's FORMAT). Needs a new field (e.g. on .hello) = format bump. Report to parent, don't do.
- TODO: after B's suite: focused BlockingCallTests, iOS build, commit, full suite, PR.
