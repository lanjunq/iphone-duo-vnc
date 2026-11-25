#!/bin/zsh
# Release-on-background check: a drag (tap-and-a-half) is under way when the app goes to the
# background; the Mac must receive the mouse button's release before the connection closes, so no
# button stays held. Judged by the rfbmock event log: the last pointer message before the disconnect
# has no buttons.
#
#   zsh scripts/background-release.sh     # exit 0 = PASS, 1 = FAIL, 2 = could not run
#
# Environment: BACKGROUND_NO_BUILD=1 reuses the last Debug build, BACKGROUND_KEEP_BOOTED=1 leaves the
# simulator running. Files: build/background-release/ (scenario, event log, app and server logs).
set -u
cd "$(dirname "$0")/.."
source scripts/lib.sh
STATE=build/background-release
EVENTS=$STATE/events.jsonl
mkdir -p $STATE

trap 'lib_cleanup ${BACKGROUND_KEEP_BOOTED:-0}' EXIT
trap 'exit 2' INT TERM
die() { echo "background-release: $*" >&2; exit 2; }

sim_claim || exit 2
rm -f $EVENTS

# A tap, then a touch that drags slowly for 10 s: the app goes to the background in the middle of it.
cat > $STATE/scenario.json <<'EOF'
{"scenarios": [{"name": "drag-held", "about": "a drag under way when the app goes to the background",
  "gesture": [{"op": "tap", "at": "desktop"}, {"op": "wait", "duration": 0.12},
              {"op": "swipe", "at": "desktop", "by": [120, 0], "duration": 10}],
  "expect": [["released"]]}]}
EOF

rfbmock_build $STATE || die "cannot build rfbmock"
"$RFBMOCK" gestures expand $STATE/scenario.json > $STATE/playback.json || die "cannot expand the scenario"
sim_boot || die "cannot boot the simulator"
if [ "${BACKGROUND_NO_BUILD:-0}" != 1 ]; then
  echo "building the Debug app"
  app_build Debug $STATE/xcodebuild.log || die "cannot build the app"
fi
app_install Debug || die "cannot install the app"
xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
DATA=$(xcrun simctl get_app_container "$UDID" $BUNDLE data) || die "no app data container"
mkdir -p "$DATA/tmp"
cp $STATE/playback.json "$DATA/tmp/background-release-playback.json"

rfbmock_start $STATE $EVENTS || die "cannot start rfbmock"
SIMCTL_CHILD_DUOVNC_GESTURE_SCRIPT="$DATA/tmp/background-release-playback.json" \
  xcrun simctl launch --stdout="$PWD/$STATE/app.log" --stderr="$PWD/$STATE/app.log" "$UDID" $BUNDLE \
  -DuoVNCOrientation portrait > /dev/null || die "launch failed"

# Prints "drag" once a button is held after the scenario began, "released" / "held" once the
# connection closed (by whether the last pointer message before it had no buttons).
judge() {
  python3 - $EVENTS <<'EOF'
import json, sys
began = dragging = False
last_buttons = None
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("type") == "cuttext" and e.get("text") == "gesture-script begin drag-held":
        began = True
    elif began and e.get("type") == "pointer":
        last_buttons = e.get("buttons", 0)
        dragging = dragging or last_buttons != 0
    elif began and dragging and e.get("type") == "disconnect":
        print("released" if last_buttons == 0 else "held")
        sys.exit(0)
print("drag" if dragging else "waiting")
EOF
}

DEADLINE=$(( $(date +%s) + 90 ))
until [ "$(judge 2> /dev/null)" = drag ]; do
  [ $(date +%s) -ge $DEADLINE ] && { tail -20 $STATE/app.log >&2; die "the drag never started"; }
  sleep 0.2
done
sleep 0.5
echo "drag under way; sending the app to the background"
xcrun simctl launch "$UDID" com.apple.Preferences > /dev/null || die "cannot open Settings"
DEADLINE=$(( $(date +%s) + 15 ))
while true; do
  RESULT=$(judge 2> /dev/null)
  case $RESULT in
    released) echo "the button was released before the disconnect"; echo PASS; exit 0 ;;
    held) echo "FAIL: the connection closed with the button still held (log: $EVENTS)"; exit 1 ;;
  esac
  [ $(date +%s) -ge $DEADLINE ] && { echo "FAIL: the session did not disconnect within 15 s"; exit 1; }
  sleep 0.2
done
