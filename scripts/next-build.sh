#!/usr/bin/env bash
# Prints build=<n> and publish=<true|false> for $GITHUB_OUTPUT.
# The build number is the last published release + 1, so failed runs and
# test-only pushes don't use numbers up. publish is false when nothing that goes
# into the app changed since the last release.
set -euo pipefail
last=$(gh release list --limit 100 --json tagName -q '.[].tagName' \
  | sed -n 's/^build-\([0-9]*\)$/\1/p' | sort -n | tail -1)
last=${last:-0}
echo "build=$((last + 1))"
if [ "$last" -gt 0 ] && git rev-parse -q --verify "refs/tags/build-$last" >/dev/null \
  && git diff --quiet "build-$last" HEAD -- Novelette project.yml scripts/build-ipa.sh; then
  echo "publish=false"
else
  echo "publish=true"
fi
