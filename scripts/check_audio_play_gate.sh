#!/bin/sh
# Fail if any AVAudioPlayerNode.play() call sits outside SpatialAudioCenter.start(_:).
# Same rule as AudioPlayGateTests. Run from the repo root (or a worktree).
set -e
root=$(git rev-parse --show-toplevel)
cd "$root"
offenders=$(grep -n -E --include='*.swift' -R '[A-Za-z_][A-Za-z0-9_]*\.play\(\)' WARBLE \
  | grep -v '//' \
  | grep -v 'SpatialAudioCenter.swift:.*node\.play()' \
  || true)
# Keep only no-arg .play() lines that are not the allowed start(_:) body.
# grep -v above is a coarse filter; also drop comment-only leftovers.
if [ -n "$offenders" ]; then
  echo "AVAudioPlayerNode.play() must go through SpatialAudioCenter.start(_:):" >&2
  echo "$offenders" >&2
  exit 1
fi
echo "audio play gate: ok"
