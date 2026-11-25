#!/bin/zsh
# Black-screen regression: the session must show the desktop after connecting and again after the app
# went to the background and came back (which drops the connection and reconnects), against an
# rfbmock that answers each connection's first update request with only the cursor shape (the
# answer that once left a black screen with a live cursor). Judged by screenshots of the simulator.
#
#   zsh scripts/background-return.sh     # exit 0 = PASS, 1 = FAIL, 2 = could not run
#
# Environment: BACKGROUND_NO_BUILD=1 reuses the last Debug build, BACKGROUND_STAY (seconds in the
# background, default 3), BACKGROUND_KEEP_BOOTED=1 leaves the simulator running.
# Files: build/background-return/ (screenshots, app and server logs).
set -u
cd "$(dirname "$0")/.."
STATE=build/background-return
BUNDLE=com.lanjunq.duovnc
mkdir -p $STATE
rm -f $STATE/*.png(N)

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
die() { echo "background-return: $*" >&2; exit 2; }

swift build --product rfbmock > $STATE/rfbmock-build.log 2>&1 || { cat $STATE/rfbmock-build.log; die "rfbmock build failed"; }
RFBMOCK="$(swift build --show-bin-path)/rfbmock"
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

PASS=$(openssl rand -hex 4)
# rfbmock picks its own port (--port 0): a port chosen here could be taken before rfbmock binds it.
RFBMOCK_VNC_PASSWORD=$PASS "$RFBMOCK" serve --port 0 --cursor-before-picture > $STATE/rfbmock.log 2>&1 &
SERVER_PID=$!
for i in {1..300}; do grep -q serving $STATE/rfbmock.log 2> /dev/null && break; sleep 0.1; done
grep -q serving $STATE/rfbmock.log || { cat $STATE/rfbmock.log; die "rfbmock did not start"; }
PORT=$(sed -nE 's/.*serving .* on 127\.0\.0\.1:([0-9]+) .*/\1/p' $STATE/rfbmock.log | head -1)
[ -n "$PORT" ] || { cat $STATE/rfbmock.log; die "cannot read rfbmock's port"; }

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

SINCE=$(date '+%Y-%m-%d %H:%M:%S')
APP_PID=$(SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$PORT SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$PASS \
  xcrun simctl launch --stdout="$PWD/$STATE/app.log" --stderr="$PWD/$STATE/app.log" "$UDID" $BUNDLE | awk '{ print $NF }') \
  || die "launch failed"
[ -n "$APP_PID" ] || die "launch failed"
check_picture connect "$SINCE" || exit 1

# To the background (another app in front) and back: the session disconnects and reconnects.
xcrun simctl launch "$UDID" com.apple.Preferences > /dev/null || die "cannot open Settings"
sleep ${BACKGROUND_STAY:-3}
SINCE=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch "$UDID" $BUNDLE > /dev/null || die "cannot bring the app back"
check_picture return "$SINCE" || exit 1
echo "PASS"
