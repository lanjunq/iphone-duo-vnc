#!/bin/zsh
# Input oracle: the app connects to the `rfbmock` demo server, which logs every pointer and key event
# it receives; gestures are then checked against that log instead of screenshots.
#
#   zsh scripts/oracle.sh up        # build the Debug app, boot the oracle simulator, start rfbmock,
#                                   # launch the app connected to it
#   zsh scripts/oracle.sh mark      # prints the log's line count: pass it as --from to check only
#                                   # what came after
#   zsh scripts/oracle.sh check [--from N] CHECK [ARGS...]   # exit 0 = PASS, 1 = FAIL
#   zsh scripts/oracle.sh summary [--from N]                 # the reduced event sequence
#   zsh scripts/oracle.sh down      # stop rfbmock and the app, shut the simulator down (kept;
#                                   # ORACLE_KEEP_BOOTED=1 leaves a shared simulator running)
#   zsh scripts/oracle.sh serve [rfbmock serve options]      # just the server, in the foreground
#
# Checks: moves-only, no-buttons, no-keys, clicks [N] [left|middle|right], right-click, drag.
# Environment: ORACLE_SIM (simulator name, default "iPhone Duo oracle"; created if missing),
# ORACLE_PORT (default 5999), ORACLE_EVENTS (default build/oracle/events.jsonl), ORACLE_NO_BUILD=1
# to reuse the last app build. The simulator is looked up by name; nothing uses "booted".
set -eu
cd "$(dirname "$0")/.."
SIM_NAME=${ORACLE_SIM:-"iPhone Duo oracle"}
PORT=${ORACLE_PORT:-5999}
STATE=build/oracle
EVENTS=${ORACLE_EVENTS:-$STATE/events.jsonl}
BUNDLE=com.lanjunq.duovnc
DEVICE_TYPE=com.apple.CoreSimulator.SimDeviceType.iPhone-Duo

rfbmock() {
  swift build --product rfbmock > $STATE/rfbmock-build.log 2>&1 || { cat $STATE/rfbmock-build.log; exit 1; }
  "$(swift build --show-bin-path)/rfbmock" "$@"
}

sim_udid() {
  xcrun simctl list devices -j | python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name and d.get("isAvailable", True):
            print(d["udid"]); sys.exit(0)
' "$SIM_NAME"
}

mkdir -p $STATE
cmd=${1:-}
[ $# -gt 0 ] && shift
case $cmd in
  serve)
    rfbmock serve "$@" ;;
  check|summary)
    rfbmock $cmd "$EVENTS" "$@" ;;
  mark)
    if [ -f "$EVENTS" ]; then wc -l < "$EVENTS" | tr -d ' '; else echo 0; fi ;;
  up)
    UDID=$(sim_udid)
    if [ -z "$UDID" ]; then
      # The iPhone Duo device type needs an iOS 27.2 runtime; prefer the Duo-specific one.
      RUNTIME=$(xcrun simctl list runtimes | awk '/iOS 27\.2/ { for (i = 1; i <= NF; i++) if ($i ~ /^com\.apple\.CoreSimulator\.SimRuntime\./) print $i }' | sort -r | head -1)
      UDID=$(xcrun simctl create "$SIM_NAME" $DEVICE_TYPE "$RUNTIME")
      echo "created simulator \"$SIM_NAME\""
    fi
    xcrun simctl bootstatus "$UDID" -b > /dev/null
    if [ "${ORACLE_NO_BUILD:-0}" != 1 ]; then
      xcodegen generate > /dev/null
      xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration Debug -destination "id=$UDID" \
        -derivedDataPath build/DerivedData build > $STATE/xcodebuild.log 2>&1 \
        || { grep -E 'error' $STATE/xcodebuild.log; exit 1; }
    fi
    xcrun simctl install "$UDID" build/DerivedData/Build/Products/Debug-iphonesimulator/DuoVNC.app
    # A fresh throwaway password per run, shared by server and app through the environment only.
    PASS=$(openssl rand -hex 4)
    if [ -f $STATE/rfbmock.pid ]; then kill "$(cat $STATE/rfbmock.pid)" 2> /dev/null || true; fi
    swift build --product rfbmock > $STATE/rfbmock-build.log 2>&1 || { cat $STATE/rfbmock-build.log; exit 1; }
    RFBMOCK_VNC_PASSWORD=$PASS nohup "$(swift build --show-bin-path)/rfbmock" serve --port $PORT --events "$EVENTS" \
      > $STATE/rfbmock.log 2>&1 &
    echo $! > $STATE/rfbmock.pid
    for i in {1..50}; do grep -q serving $STATE/rfbmock.log 2> /dev/null && break; sleep 0.1; done
    cat $STATE/rfbmock.log
    xcrun simctl terminate "$UDID" $BUNDLE 2> /dev/null || true
    SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$PORT SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$PASS \
      xcrun simctl launch "$UDID" $BUNDLE > /dev/null
    # Connected once the client finished the handshake (input flows about 2.5 s later).
    for i in {1..100}; do grep -q '"type":"init"' "$EVENTS" 2> /dev/null && break; sleep 0.1; done
    grep -q '"type":"init"' "$EVENTS" || { echo "the app did not connect" >&2; exit 1; }
    echo "app connected; events -> $EVENTS" ;;
  down)
    if [ -f $STATE/rfbmock.pid ]; then kill "$(cat $STATE/rfbmock.pid)" 2> /dev/null || true; rm -f $STATE/rfbmock.pid; fi
    UDID=$(sim_udid)
    if [ -n "$UDID" ]; then
      xcrun simctl terminate "$UDID" $BUNDLE 2> /dev/null || true
      [ "${ORACLE_KEEP_BOOTED:-0}" = 1 ] || xcrun simctl shutdown "$UDID" 2> /dev/null || true
    fi ;;
  *)
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
