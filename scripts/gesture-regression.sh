#!/bin/zsh
# Gesture regression: plays every scenario of scripts/gesture-scenarios.json in the Debug app on this
# worktree's simulator, against a fresh rfbmock, and checks what the server received. No screen, no
# touch injection tool, no person needed.
#
#   zsh scripts/gesture-regression.sh            # exit 0 = all scenarios PASS, 1 = some FAIL, 2 = could not run
#
# Steps: boot the worktree's simulator (scripts/sim.sh), build and install the Debug app, start
# rfbmock on a free local port with a throwaway VNC password, expand the scenarios into a touch
# timeline (`rfbmock gestures expand`), launch the app so it auto-connects and plays the timeline,
# wait for its "done" marker, check each scenario's window of the event log (`rfbmock gestures
# check`), then stop the app and the server and shut the simulator down.
#
# Environment: GESTURE_SCENARIOS (default scripts/gesture-scenarios.json), GESTURE_NO_BUILD=1 reuses the
# last app build, GESTURE_KEEP_BOOTED=1 leaves the simulator running, GESTURE_VERBOSE=1 prints every
# check of passing scenarios too, GESTURE_TIMEOUT (seconds to wait for playback, default 240).
# Files: build/gestures/ (events.jsonl, playback.json, app and server logs).
set -u
cd "$(dirname "$0")/.."
STATE=build/gestures
SCENARIOS=${GESTURE_SCENARIOS:-scripts/gesture-scenarios.json}
EVENTS=$STATE/events.jsonl
BUNDLE=com.lanjunq.duovnc
STARTED=$(date +%s)
mkdir -p $STATE
rm -f $EVENTS $STATE/app.log

UDID=""
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2> /dev/null
  if [ -n "$UDID" ]; then
    xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
    [ "${GESTURE_KEEP_BOOTED:-0}" = 1 ] || zsh scripts/sim.sh shutdown
  fi
}
trap cleanup EXIT
trap 'exit 2' INT TERM
die() { echo "gesture-regression: $*" >&2; exit 2; }

swift build --product rfbmock > $STATE/rfbmock-build.log 2>&1 || { cat $STATE/rfbmock-build.log; die "rfbmock build failed"; }
RFBMOCK="$(swift build --show-bin-path)/rfbmock"
"$RFBMOCK" gestures expand "$SCENARIOS" > $STATE/playback.json || die "cannot expand $SCENARIOS"

UDID=$(zsh scripts/sim.sh boot) || die "cannot boot the simulator"
echo "simulator \"$(zsh scripts/sim.sh name)\" booted"

if [ "${GESTURE_NO_BUILD:-0}" != 1 ]; then
  echo "building the Debug app"
  xcodegen generate > /dev/null || die "xcodegen failed"
  xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration Debug -destination "id=$UDID" \
    -derivedDataPath build/DerivedData build > $STATE/xcodebuild.log 2>&1 \
    || { grep -E 'error' $STATE/xcodebuild.log; die "app build failed (log: $STATE/xcodebuild.log)"; }
fi
xcrun simctl install "$UDID" build/DerivedData/Build/Products/Debug-iphonesimulator/DuoVNC.app || die "install failed"
xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1

# The app reads the timeline from its own data container (too large for an environment variable).
DATA=$(xcrun simctl get_app_container "$UDID" $BUNDLE data) || die "no app data container"
mkdir -p "$DATA/tmp"
cp $STATE/playback.json "$DATA/tmp/gesture-playback.json"

# rfbmock picks a free port itself and prints it. (Picking one here and handing it over raced with the
# simulator's own connections, which could take the port in between: the listener then waited forever
# and the script reported "rfbmock did not start".)
PASS=$(openssl rand -hex 4)
RFBMOCK_VNC_PASSWORD=$PASS "$RFBMOCK" serve --port 0 --events $EVENTS > $STATE/rfbmock.log 2>&1 &
SERVER_PID=$!
for i in {1..300}; do grep -q serving $STATE/rfbmock.log 2> /dev/null && break; sleep 0.1; done
grep -q serving $STATE/rfbmock.log || { cat $STATE/rfbmock.log; die "rfbmock did not start"; }
PORT=$(sed -nE 's/.* on 127\.0\.0\.1:([0-9]+) .*/\1/p' $STATE/rfbmock.log | head -1)
[ -n "$PORT" ] || { cat $STATE/rfbmock.log; die "cannot read rfbmock's port"; }

# Natural scrolling on, portrait: what the scenarios expect.
SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$PORT SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$PASS \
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
