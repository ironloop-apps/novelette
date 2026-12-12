#!/usr/bin/env bash
# Fast checks before pushing to main (seconds, runs on Linux or macOS):
# the Foundation-only unit tests, plus Xcode rules SwiftPM doesn't enforce.
set -euo pipefail
cd "$(dirname "$0")/.."

# Xcode refuses two sources with the same file name in one target.
for dir in Novelette NoveletteTests NoveletteUITests; do
  dups=$(find "$dir" -name '*.swift' -printf '%f\n' 2>/dev/null | sort | uniq -d || true)
  if [ -n "$dups" ]; then echo "duplicate file names in $dir: $dups"; exit 1; fi
done

swift test 2>&1 | grep -E "error:|failed|Executed .* tests" | tail -5
test "${PIPESTATUS[0]}" -eq 0
echo "prepush: ok"
