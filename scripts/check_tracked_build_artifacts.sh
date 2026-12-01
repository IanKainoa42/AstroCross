#!/usr/bin/env bash
# Fail if git tracks Xcode build products or any single file larger than 10 MB.
# Intended for CI and pre-push hygiene (IAN-635).
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

MAX_BYTES=$((10 * 1024 * 1024))
FAILED=0

artifact_pattern='(\.xcarchive/|\.xcarchive$|\.ipa$|\.dSYM/|\.dSYM$|\.dSYM\.zip$)'
if bad=$(git ls-files | grep -E "$artifact_pattern" || true); then
  if [[ -n "$bad" ]]; then
    echo "ERROR: tracked Xcode build artifacts (remove from git and add to .gitignore):"
    echo "$bad"
    FAILED=1
  fi
fi

while IFS= read -r -d '' path; do
  [[ -f "$path" ]] || continue
  size=$(stat -c%s "$path" 2>/dev/null || stat -f%z "$path")
  if (( size > MAX_BYTES )); then
    echo "ERROR: tracked file exceeds 10 MB: $path ($size bytes)"
    FAILED=1
  fi
done < <(git ls-files -z)

if (( FAILED != 0 )); then
  exit 1
fi

echo "OK: no tracked build artifacts or files over 10 MB."