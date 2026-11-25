#!/bin/zsh
# Black-screen regression: the session must show the desktop after connecting and again after the app
# went to the background and came back (which drops the connection and reconnects), with no tap.
# Judged by screenshots of the simulator. Two server behaviours that once left a black screen with a
# live cursor, one rfbmock run each:
#   cursor  each connection's first update request is answered with only the cursor shape
#   black   a connection opened after a quiet spell (and the first one) gets a black picture that
#           stays black, as macOS Screen Sharing does; only a fresh connection gets the real one
#
#   zsh scripts/background-return.sh     # exit 0 = PASS, 1 = FAIL, 2 = could not run
#
# Environment: BACKGROUND_NO_BUILD=1 reuses the last Debug build, BACKGROUND_STAY (seconds in the
# background, default 3), BACKGROUND_KEEP_BOOTED=1 leaves the simulator running.
# Files: build/background-return/ (screenshots, event log, app and server logs).
set -u
cd "$(dirname "$0")/.."
source scripts/lib.sh
STATE=build/background-return
mkdir -p $STATE

trap 'lib_cleanup ${BACKGROUND_KEEP_BOOTED:-0}' EXIT
trap 'exit 2' INT TERM
die() { echo "background-return: $*" >&2; exit 2; }

sim_claim || exit 2
rm -f $STATE/*.png(N) $STATE/events.jsonl
rfbmock_build $STATE || die "cannot build rfbmock"
sim_boot || die "cannot boot the simulator"
if [ "${BACKGROUND_NO_BUILD:-0}" != 1 ]; then
  echo "building the Debug app"
  app_build Debug $STATE/xcodebuild.log || die "cannot build the app"
fi
app_install Debug || die "cannot install the app"
xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1

# Waits up to 30 s, from time $2, for the app (process $APP_PID) to report its overlay gone (the Debug
# build logs "DuoVNC overlay none" when it believes the desktop is live), then checks a screenshot of
# either screen: the desktop must really be there. $1 names the screenshots.
check_picture() {
  local name=$1 since=$2 deadline=$(( $(date +%s) + 30 )) display share=""
  until xcrun simctl spawn "$UDID" log show --start "$since" --style compact \
      --predicate "processID == $APP_PID AND eventMessage CONTAINS \"DuoVNC overlay none\"" 2> /dev/null | grep -q "overlay none"; do
    [ $(date +%s) -ge $deadline ] && { echo "$name: FAIL, the session never settled within 30 s"; return 1; }
    sleep 1
  done
  sleep 1
  for display in primary primary-1; do
    xcrun simctl io "$UDID" screenshot --display=$display "$STATE/$name-$display.png" > /dev/null 2>&1 || continue
    if share=$(xcrun swift scripts/picture-check.swift "$STATE/$name-$display.png"); then
      echo "$name: desktop shown ($share of the $display screen lit)"
      return 0
    fi
  done
  echo "$name: FAIL, the session shows no desktop (lit share $share; screenshots in $STATE)"
  return 1
}

# One server behaviour: $1 names it, the rest are rfbmock options.
scenario() {
  local name=$1
  shift
  echo "scenario $name"
  rfbmock_start $STATE $STATE/events.jsonl "$@" || die "cannot start rfbmock"
  SINCE=$(date '+%Y-%m-%d %H:%M:%S')
  APP_PID=$(xcrun simctl launch --stdout="$PWD/$STATE/app-$name.log" --stderr="$PWD/$STATE/app-$name.log" "$UDID" $BUNDLE | awk '{ print $NF }') \
    || die "launch failed"
  [ -n "$APP_PID" ] || die "launch failed"
  check_picture $name-connect "$SINCE" || return 1

  # To the background (another app in front) and back: the session disconnects and reconnects.
  xcrun simctl launch "$UDID" com.apple.Preferences > /dev/null || die "cannot open Settings"
  sleep ${BACKGROUND_STAY:-3}
  SINCE=$(date '+%Y-%m-%d %H:%M:%S')
  xcrun simctl launch "$UDID" $BUNDLE > /dev/null || die "cannot bring the app back"
  check_picture $name-return "$SINCE" || return 1
  xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
  kill $RFBMOCK_PID 2> /dev/null
  RFBMOCK_PID=""
}

scenario cursor --cursor-before-picture || exit 1
# The stay in the background (BACKGROUND_STAY, default 3 s) is longer than the quiet spell.
scenario black --black-after-idle 2000 || exit 1
echo "PASS"
