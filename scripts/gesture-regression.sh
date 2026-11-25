#!/bin/zsh
# Gesture regression: plays every scenario of scripts/gesture-scenarios.json in the Debug app on this
# worktree's simulator, against a fresh rfbmock, and checks what the server received. No screen, no
# touch injection tool, no person needed.
#
#   zsh scripts/gesture-regression.sh            # exit 0 = all scenarios PASS, 1 = some FAIL, 2 = could not run
#
# Steps (the shared ones live in scripts/lib.sh): claim and boot the worktree's simulator, build and
# install the Debug app, start rfbmock on a free local port with a throwaway VNC password, expand
# the scenarios into a touch timeline (`rfbmock gestures expand`), launch the app so it
# auto-connects and plays the timeline, wait for its "done" marker, check each scenario's window of
# the event log (`rfbmock gestures check`), then stop the app and the server and shut the simulator down.
#
# Environment: GESTURE_SCENARIOS (default scripts/gesture-scenarios.json), GESTURE_NO_BUILD=1 reuses the
# last app build, GESTURE_KEEP_BOOTED=1 leaves the simulator running, GESTURE_VERBOSE=1 prints every
# check of passing scenarios too, GESTURE_TIMEOUT (seconds to wait for playback, default 240).
# Files: build/gestures/ (events.jsonl, playback.json, app and server logs).
set -u
cd "$(dirname "$0")/.."
source scripts/lib.sh
STATE=build/gestures
SCENARIOS=${GESTURE_SCENARIOS:-scripts/gesture-scenarios.json}
EVENTS=$STATE/events.jsonl
STARTED=$(date +%s)
mkdir -p $STATE

trap 'lib_cleanup ${GESTURE_KEEP_BOOTED:-0}' EXIT
trap 'exit 2' INT TERM
die() { echo "gesture-regression: $*" >&2; exit 2; }

sim_claim || exit 2
rm -f $EVENTS $STATE/app.log
rfbmock_build $STATE || die "cannot build rfbmock"
"$RFBMOCK" gestures expand "$SCENARIOS" > $STATE/playback.json || die "cannot expand $SCENARIOS"

sim_boot || die "cannot boot the simulator"
if [ "${GESTURE_NO_BUILD:-0}" != 1 ]; then
  echo "building the Debug app"
  app_build Debug $STATE/xcodebuild.log || die "cannot build the app"
fi
app_install Debug || die "cannot install the app"
xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1

# The app reads the timeline from its own data container (too large for an environment variable).
DATA=$(xcrun simctl get_app_container "$UDID" $BUNDLE data) || die "no app data container"
mkdir -p "$DATA/tmp"
cp $STATE/playback.json "$DATA/tmp/gesture-playback.json"

rfbmock_start $STATE $EVENTS || die "cannot start rfbmock"

# Natural scrolling on, portrait: what the scenarios expect.
SIMCTL_CHILD_DUOVNC_GESTURE_SCRIPT="$DATA/tmp/gesture-playback.json" \
  xcrun simctl launch --stdout="$PWD/$STATE/app.log" --stderr="$PWD/$STATE/app.log" "$UDID" $BUNDLE \
  -DuoVNCOrientation portrait -naturalScrolling YES > /dev/null || die "launch failed"

echo "playing $(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["scenarios"]))' $STATE/playback.json) scenarios"
DEADLINE=$(( $(date +%s) + ${GESTURE_TIMEOUT:-240} ))
until grep -q '"text":"gesture-script done"' $EVENTS 2> /dev/null; do
  if [ $(date +%s) -ge $DEADLINE ]; then
    echo "gesture-regression: timed out waiting for the app to finish; app log:" >&2
    tail -20 $STATE/app.log >&2
    break
  fi
  sleep 0.5
done

"$RFBMOCK" gestures check "$SCENARIOS" $EVENTS ${GESTURE_VERBOSE:+--verbose}
RESULT=$?
echo "took $(( $(date +%s) - STARTED )) s"
exit $RESULT
