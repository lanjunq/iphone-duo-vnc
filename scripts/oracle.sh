#!/bin/zsh
# Input oracle: the app connects to the `rfbmock` demo server, which logs every pointer and key event
# it receives; gestures are then checked against that log instead of screenshots.
#
#   zsh scripts/oracle.sh up        # build the Debug app, boot this worktree's simulator, start
#                                   # rfbmock on a free port, launch the app connected to it
#   zsh scripts/oracle.sh mark      # prints the log's line count: pass it as --from to check only
#                                   # what came after
#   zsh scripts/oracle.sh check [--from N] CHECK [ARGS...]   # exit 0 = PASS, 1 = FAIL
#   zsh scripts/oracle.sh summary [--from N]                 # the reduced event sequence
#   zsh scripts/oracle.sh down      # stop rfbmock and the app, shut the simulator down
#                                   # (ORACLE_KEEP_BOOTED=1 leaves it running)
#   zsh scripts/oracle.sh serve [rfbmock serve options]      # just the server, in the foreground
#
# Checks: moves-only, no-buttons, no-keys, clicks [N] [left|middle|right], right-click, drag.
# Environment: ORACLE_SIM (simulator name, default this worktree's own from scripts/sim.sh),
# ORACLE_EVENTS (default build/oracle/events.jsonl), ORACLE_NO_BUILD=1 to reuse the last app build.
# From `up` to `down` the simulator is claimed: other runs in this worktree refuse to start.
set -eu
cd "$(dirname "$0")/.."
source scripts/lib.sh
[ -z "${ORACLE_SIM:-}" ] || export DUOVNC_SIM_NAME=$ORACLE_SIM
STATE=build/oracle
EVENTS=${ORACLE_EVENTS:-$STATE/events.jsonl}
die() { echo "oracle: $*" >&2; exit 1; }

mkdir -p $STATE
cmd=${1:-}
[ $# -gt 0 ] && shift
case $cmd in
  serve)
    rfbmock_build $STATE || exit 1
    "$RFBMOCK" serve "$@" ;;
  check|summary)
    rfbmock_build $STATE || exit 1
    "$RFBMOCK" $cmd "$EVENTS" "$@" ;;
  mark)
    if [ -f "$EVENTS" ]; then wc -l < "$EVENTS" | tr -d ' '; else echo 0; fi ;;
  up)
    # A server left by an earlier `up` of this worktree is replaced.
    if [ -f $STATE/rfbmock.pid ]; then
      RFBMOCK_PID=$(cat $STATE/rfbmock.pid)
      sim_claim $RFBMOCK_PID || exit 1
      kill $RFBMOCK_PID 2> /dev/null || true
      rm -f $STATE/rfbmock.pid
    fi
    sim_claim || exit 1
    trap 'lib_cleanup ${ORACLE_KEEP_BOOTED:-0}' EXIT
    sim_boot || die "cannot boot the simulator"
    [ "${ORACLE_NO_BUILD:-0}" = 1 ] || app_build Debug $STATE/xcodebuild.log || die "cannot build the app"
    app_install Debug || die "cannot install the app"
    rfbmock_build $STATE || die "cannot build rfbmock"
    rm -f "$EVENTS"
    rfbmock_start $STATE "$EVENTS" || die "cannot start rfbmock"
    cat $STATE/rfbmock.log
    xcrun simctl terminate "$UDID" $BUNDLE 2> /dev/null || true
    xcrun simctl launch "$UDID" $BUNDLE > /dev/null || die "launch failed"
    # Connected once the client finished the handshake (input flows about 2.5 s later).
    for i in {1..100}; do grep -q '"type":"init"' "$EVENTS" 2> /dev/null && break; sleep 0.1; done
    grep -q '"type":"init"' "$EVENTS" || die "the app did not connect"
    # Leave the server running and hand it the claim until `down`.
    echo $RFBMOCK_PID > $STATE/rfbmock.pid
    sim_claim $RFBMOCK_PID
    trap - EXIT
    echo "app connected; events -> $EVENTS" ;;
  down)
    if [ -f $STATE/rfbmock.pid ]; then RFBMOCK_PID=$(cat $STATE/rfbmock.pid); rm -f $STATE/rfbmock.pid; fi
    sim_claim $RFBMOCK_PID || exit 1
    UDID=$(zsh scripts/sim.sh udid)
    lib_cleanup ${ORACLE_KEEP_BOOTED:-0} ;;
  *)
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
