#!/usr/bin/env bash
# Runs every UI tour on this one machine: the app is built once, then each tour runs by itself, so
# a failing one doesn't stop the rest. Screenshots and logs land in build/tours/<tour>/.
# Usage: ui-tours.sh BUILD_NUMBER
set -uo pipefail
cd "$(dirname "$0")/.."
BUILD_NUMBER=$1
TOURS="${TOURS:-iphone:HoldTours ipad:HoldTours iphone:ReaderCloseTours ipad:ReaderCloseTours ipad:SheetTours ipad:PadLayoutTours ipad11:PadLayoutTours ipad11:ReturnTours iphone:ReturnTours iphone:ListTours ipad:ListTours iphone:PeopleTours ipad:PeopleTours iphone:MomentTours ipad:MomentTours iphone:BookAIFeatureTours ipad:BookAIFeatureTours iphone:BookToolTours ipad:BookToolTours iphone:NotebookTours ipad:NotebookTours iphone:NovelEveningTours ipad:NovelEveningTours iphone:NovelDailyTours ipad:NovelDailyTours iphone:BookAITours iphone:ReaderTours iphone:LibraryTours iphone:NovelTours iphone:AppTours}"
DD="$PWD/build/tours-dd"
mkdir -p build/tours

# Release, so the timings the tours check are the ones the phone sees.
common=(-configuration Release -project Novelette.xcodeproj -scheme NoveletteUITours -derivedDataPath "$DD")
echo "::group::Build for the tours"
if ! xcodebuild build-for-testing "${common[@]}" -destination "generic/platform=iOS Simulator" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" > build/tours/build.log 2>&1; then
  grep "error:" build/tours/build.log | head -50
  tail -25 build/tours/build.log
  exit 1
fi
echo "::endgroup::"

failed=""
for entry in $TOURS; do
  device=${entry%%:*}; tour=${entry#*:}
  name=${tour//\//-}; [ "$device" != iphone ] && name="$tour-$device"
  out="build/tours/$name"; mkdir -p "$out"
  echo "::group::$name"
  if ! udid=$(DEVICE=$device scripts/pick-sim.sh) || [ -z "$udid" ]; then
    echo "no $device simulator"; failed="$failed $name"; echo "::endgroup::"; continue
  fi
  # A cold simulator sometimes times out launching the app on the first test.
  if [ "$udid" != "${last:-}" ]; then xcrun simctl shutdown all 2>/dev/null || true; last=$udid; fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b > /dev/null || true
  # How a page moves under a finger is only seen in a film.
  film=""
  if [[ "$tour" == ReturnTours* ]]; then
    echo "FILM $(date +%s)" > "$out/film.txt"
    xcrun simctl io "$udid" recordVideo --codec=h264 --force "$out/film.mp4" 2>> "$out/film.txt" & film=$!
  fi
  xcodebuild test-without-building "${common[@]}" -destination "id=$udid" \
    -only-testing:"NoveletteUITests/$tour" -retry-tests-on-failure -test-iterations 2 \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -maximum-test-execution-time-allowance 900 \
    -resultBundlePath "build/$name.xcresult" > "$out/test.log" 2>&1
  status=$?
  if [ -n "$film" ]; then kill -INT "$film"; wait "$film" || true; fi
  grep -E "error:|Test Case .*(passed|failed)|Executed [0-9]+ test|SLOW:" "$out/test.log" | sed 's#^/Users/runner/work/[^ ]*/##' | head -200 || true
  # A class that ran nothing is a failure too.
  grep -qE "Executed [1-9][0-9]* test" "$out/test.log" || { echo "$name ran no tests"; tail -15 "$out/test.log"; status=1; }
  [ $status -eq 0 ] || failed="$failed $name"
  scripts/export-shots.sh "build/$name.xcresult" "$out/shots" || true
  echo "::endgroup::"
done

if [ -n "$failed" ]; then echo "failed:$failed"; exit 1; fi
echo "all tours passed"
