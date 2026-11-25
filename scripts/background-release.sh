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
STATE=build/background-release
BUNDLE=com.lanjunq.duovnc
EVENTS=$STATE/events.jsonl
mkdir -p $STATE
rm -f $EVENTS

UDID=""
SERVER_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2> /dev/null
  if [ -n "$UDID" ]; then
    xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
    [ "${BACKGROUND_KEEP_BOOTED:-0}" = 1 ] || zsh scripts/sim.sh shutdown
  fi
}
trap cleanup EXIT
trap 'exit 2' INT TERM
die() { echo "background-release: $*" >&2; exit 2; }

# A tap, then a touch that drags slowly for 10 s: the app goes to the background in the middle of it.
cat > $STATE/scenario.json <<'EOF'
{"scenarios": [{"name": "drag-held", "about": "a drag under way when the app goes to the background",
  "gesture": [{"op": "tap", "at": "desktop"}, {"op": "wait", "duration": 0.12},
              {"op": "swipe", "at": "desktop", "by": [120, 0], "duration": 10}],
  "expect": [["released"]]}]}
EOF

swift build --product rfbmock > $STATE/rfbmock-build.log 2>&1 || { cat $STATE/rfbmock-build.log; die "rfbmock build failed"; }
RFBMOCK="$(swift build --show-bin-path)/rfbmock"
"$RFBMOCK" gestures expand $STATE/scenario.json > $STATE/playback.json || die "cannot expand the scenario"
UDID=$(zsh scripts/sim.sh boot) || die "cannot boot the simulator"
if [ "${BACKGROUND_NO_BUILD:-0}" != 1 ]; then
  echo "building the Debug app"
  xcodegen generate > /dev/null || die "xcodegen failed"
  xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration Debug -destination "id=$UDID" \
    -derivedDataPath build/DerivedData build > $STATE/xcodebuild.log 2>&1 \
    || { grep -E 'error' $STATE/xcodebuild.log; die "app build failed (log: $STATE/xcodebuild.log)"; }
fi
xcrun simctl install "$UDID" build/DerivedData/Build/Products/Debug-iphonesimulator/DuoVNC.app || die "install failed"
xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
DATA=$(xcrun simctl get_app_container "$UDID" $BUNDLE data) || die "no app data container"
mkdir -p "$DATA/tmp"
cp $STATE/playback.json "$DATA/tmp/background-release-playback.json"

PASS=$(openssl rand -hex 4)
RFBMOCK_VNC_PASSWORD=$PASS "$RFBMOCK" serve --port 0 --events $EVENTS > $STATE/rfbmock.log 2>&1 &
SERVER_PID=$!
for i in {1..300}; do grep -q serving $STATE/rfbmock.log 2> /dev/null && break; sleep 0.1; done
grep -q serving $STATE/rfbmock.log || { cat $STATE/rfbmock.log; die "rfbmock did not start"; }
PORT=$(sed -nE 's/.* on 127\.0\.0\.1:([0-9]+) .*/\1/p' $STATE/rfbmock.log | head -1)
[ -n "$PORT" ] || { cat $STATE/rfbmock.log; die "cannot read rfbmock's port"; }

SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$PORT SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$PASS \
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
