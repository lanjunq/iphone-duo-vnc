#!/bin/zsh
# Tap-to-picture latency from the app's signposts (names: Sources/RFBBase/PerfSignposts.swift).
# Builds the Profile configuration (Release optimization + launch hooks), launches the app connected
# to a server, records the signposts with `xctrace` for a while, and prints count / p50 / p95 / max
# for every stage plus the end-to-end time from a click leaving the app to the next frame drawn.
#
#   zsh scripts/perf.sh sim [--seconds N] [--taps N] [--no-build]
#       This worktree's simulator (scripts/sim.sh) against a local rfbmock; the app taps N times by
#       itself (default 10). The simulator is shut down afterwards (PERF_KEEP_BOOTED=1 keeps it).
#   zsh scripts/perf.sh device --host HOST [--device UDID] [--port N] [--env-file FILE] [--key SHA256]
#                              [--seconds N] [--taps N] [--no-build]
#       A connected, unlocked phone (default: the first one `xcrun devicectl list devices` lists, as in
#       scripts/install-device.sh; DUOVNC_DEVICE works too), logging in to HOST with a macOS account:
#       DUOVNC_USER / DUOVNC_PASS from FILE (default .test-account.env) or from the environment. --key (or DUOVNC_AUTO_KEY) is the pinned key
#       fingerprint; without it the phone shows the trust prompt once per run. Default --taps 0: tap
#       the screen by hand while it records (default 30 s). Credentials only travel in environment
#       variables (DEVICECTL_CHILD_*), never on a command line.
#   zsh scripts/perf.sh report TRACE
#       The table for an existing trace.
#
# --taps N > 0 makes the app click at its cursor N times, 1 s apart, starting 3 s after input opens.
# Traces and tables go to build/perf/. Simulator numbers only check the tooling: its CPU and GPU are
# the Mac's, and rfbmock sends far fewer and smaller updates than a real Mac.
set -eu
SELF=${0:A}
cd "$(dirname "$0")/.."
OUT=build/perf
BUNDLE=com.lanjunq.duovnc
SUBSYSTEM=com.lanjunq.duovnc.perf
PORT_SIM=${PERF_PORT:-5997}
mkdir -p $OUT

usage() { sed -n '2,23p' "$SELF" | sed 's/^# \{0,1\}//'; exit 2; }

# The table for trace $1 (also written next to it as .txt).
report() {
  local trace=$1 base=${1%.trace}
  xcrun xctrace show "$trace" --track "os_signpost/$SUBSYSTEM" --list "List: Intervals" --format markdown > $base.intervals.md
  xcrun xctrace show "$trace" --track "os_signpost/$SUBSYSTEM" --list "List: Events" --format markdown > $base.events.md
  python3 - $base.intervals.md $base.events.md <<'PY' | tee $base.txt
import re, sys

def table(path):
    rows, header = [], None
    for line in open(path, encoding="utf-8"):
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if header is None:
            header = cells
        elif not all(set(c) <= {"-", ":"} for c in cells):
            rows.append(dict(zip(header, cells)))
    return rows

def ms_of_time(text):
    # "00:08.349.961" or "01:02:03.004.005": [h:]m:s.ms.us
    parts = text.split(":")
    sec, msec, usec = (parts[-1].split(".") + ["0", "0"])[:3]
    minutes = sum(int(p) * 60 ** i for i, p in enumerate(reversed(parts[:-1])))
    return minutes * 60000 + int(sec) * 1000 + int(msec) + int(usec) / 1000

UNITS = {"ns": 1e-6, "µs": 1e-3, "us": 1e-3, "ms": 1, "s": 1000, "min": 60000}
def ms_of_duration(text):
    m = re.match(r"([\d.,]+)\s*(\S+)", text)
    return float(m.group(1).replace(",", "")) * UNITS[m.group(2)]

intervals = []
for r in table(sys.argv[1]):
    start = ms_of_time(r["Start"])
    intervals.append({"name": r["Name"], "start": start, "end": start + ms_of_duration(r["Duration"]),
                      "msg": r.get("End Message", "")})
events = [{"name": r["Name"], "t": ms_of_time(r["Timestamp"]), "msg": r["Message"]} for r in table(sys.argv[2])]
intervals.sort(key=lambda i: i["start"])
events.sort(key=lambda e: e["t"])

rows = []
def stat(label, values):
    if not values:
        rows.append((label, 0, "-", "-", "-"))
        return
    v = sorted(values)
    pick = lambda q: v[min(len(v) - 1, max(0, int(-(-q * len(v) // 1)) - 1))]   # nearest rank
    rows.append((label, len(v), "%.1f" % pick(0.5), "%.1f" % pick(0.95), "%.1f" % v[-1]))

def durations(name, fresh=None):
    return [i["end"] - i["start"] for i in intervals if i["name"] == name
            and (fresh is None or ("fresh=1" in i["msg"]) == fresh)]

# Every occurrence of each interval.
stat("receive and decode", durations("receive and decode"))
stat("upload (main thread)", durations("upload"))
stat("  of which: wait for GPU", durations("wait for GPU"))
stat("draw (main thread)", durations("draw"))
stat("GPU, new pixels", durations("GPU", fresh=True))

# Click chains: a button press leaving the app, then the first frame that arrives after it, its
# upload, and the first draw with new pixels after that upload.
touches = [e["t"] for e in events if e["name"] == "touch" and e["msg"] == "press"]
presses, releases, previous = [], [], 0
for e in events:
    if e["name"] == "sent" and e["msg"].startswith("pointer buttons="):
        buttons = int(e["msg"].split("=")[1])
        if buttons and not previous:
            presses.append(e["t"])
        if previous and not buttons:
            releases.append(e["t"])
        previous = buttons
def first(name, after, fresh=None):
    for i in intervals:
        if i["name"] == name and i["start"] >= after and (fresh is None or ("fresh=1" in i["msg"]) == fresh):
            return i
    return None
def chains_after(times):
    found, missing = [], 0
    for n, sent in enumerate(times):
        following = times[n + 1] if n + 1 < len(times) else float("inf")
        frame = first("receive and decode", sent)
        upload = frame and first("upload", frame["end"])
        draw = upload and first("draw", upload["end"], fresh=True)
        gpu = draw and first("GPU", draw["start"], fresh=True)
        if not gpu or frame["start"] > following:
            missing += 1
            continue
        touch = max([t for t in touches if t <= sent], default=None)
        found.append({"touch": touch, "sent": sent, "frame": frame, "upload": upload, "draw": draw, "gpu": gpu})
    return found, missing
chains, unanswered = chains_after(presses)
stat("click: touch -> sent (input pacing)", [c["sent"] - c["touch"] for c in chains if c["touch"] is not None])
stat("click: sent -> frame starts arriving", [c["frame"]["start"] - c["sent"] for c in chains])
stat("click: receive and decode", [c["frame"]["end"] - c["frame"]["start"] for c in chains])
stat("click: decoded -> upload starts", [c["upload"]["start"] - c["frame"]["end"] for c in chains])
stat("click: upload", [c["upload"]["end"] - c["upload"]["start"] for c in chains])
stat("click: uploaded -> draw starts", [c["draw"]["start"] - c["upload"]["end"] for c in chains])
stat("click: draw starts -> GPU done", [c["gpu"]["end"] - c["draw"]["start"] for c in chains])
stat("END TO END: sent -> frame drawn", [c["gpu"]["end"] - c["sent"] for c in chains])
stat("END TO END: touch -> frame drawn", [c["gpu"]["end"] - c["touch"] for c in chains if c["touch"] is not None])
# macOS buttons act on mouse-up, so the release matters too (sent at least 80 ms after the press).
released, _ = chains_after(releases)
stat("END TO END: release sent -> frame drawn", [c["gpu"]["end"] - c["sent"] for c in released])
stat("END TO END: touch -> release frame drawn", [c["gpu"]["end"] - c["touch"] for c in released if c["touch"] is not None])

width = max(len(r[0]) for r in rows)
print("%-*s %6s %8s %8s %8s" % (width, "stage (ms)", "count", "p50", "p95", "max"))
for r in rows:
    print("%-*s %6s %8s %8s %8s" % (width, *r))
frames = [i for i in intervals if i["name"] == "receive and decode"]
pixels = [int(m.group(1).replace(",", "")) for i in frames for m in [re.search(r"pixels=([\d,]+)", i["msg"])] if m]
if pixels:
    print("frames: %d, decoded pixels per frame p50 %d, max %d" % (len(frames), sorted(pixels)[len(pixels) // 2], max(pixels)))
print("clicks: %d pressed, %d matched to a drawn frame, %d without one" % (len(presses), len(chains), unanswered))
PY
  echo "trace: $trace"
}

# Records the signposts of process $2 on device $1 for $3 seconds into $TRACE. xctrace sometimes
# does not see a just-launched process yet (retried), and can wedge on a heavily loaded Mac (after
# the limit plus 90 s it is interrupted, then killed).
record() {
  local attempt xpid waited
  for attempt in 1 2 3; do
    xcrun xctrace record --device "$1" --instrument os_signpost --attach "$2" --time-limit ${3}s \
      --output "$TRACE" --no-prompt > $OUT/xctrace.log 2>&1 &
    xpid=$! waited=0
    while kill -0 $xpid 2> /dev/null && [ $waited -lt $(( $3 + 90 )) ]; do sleep 1; waited=$(( waited + 1 )); done
    if kill -0 $xpid 2> /dev/null; then
      echo "xctrace did not finish; stopping it" >&2
      kill -INT $xpid 2> /dev/null; sleep 15; kill -KILL $xpid 2> /dev/null || true
      return 1
    fi
    wait $xpid && return 0
    grep -q "Cannot find process" $OUT/xctrace.log || break
    rm -rf "$TRACE"; sleep 2
  done
  cat $OUT/xctrace.log >&2
  return 1
}

# xctrace on a heavily loaded Mac has been seen to drop most signposts; then the trace has fewer
# clicks than the app made.
check_taps() {
  local got
  got=$(sed -n 's/^clicks: \([0-9]*\) pressed.*/\1/p' ${TRACE%.trace}.txt)
  if [ "$TAPS" -gt 0 ] && [ "${got:-0}" -lt "$TAPS" ]; then
    echo "WARNING: the app tapped $TAPS times but the trace holds ${got:-0} clicks: xctrace lost data or the window was too short; run again" >&2
  fi
}

SECONDS_ARG="" TAPS="" BUILD=1 DEVICE="" HOST="" PORT=5900 ENV_FILE=.test-account.env KEY=${DUOVNC_AUTO_KEY:-}
mode=${1:-}
[ $# -gt 0 ] && shift
if [ "$mode" = report ]; then
  [ $# -eq 1 ] || usage
  report "$1"
  exit 0
fi
while [ $# -gt 0 ]; do
  case $1 in
    --seconds) SECONDS_ARG=$2; shift 2 ;;
    --taps) TAPS=$2; shift 2 ;;
    --no-build) BUILD=0; shift ;;
    --device) DEVICE=$2; shift 2 ;;
    --host) HOST=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --env-file) ENV_FILE=$2; shift 2 ;;
    --key) KEY=$2; shift 2 ;;
    *) usage ;;
  esac
done
TRACE=$OUT/$mode-$(date +%Y%m%d-%H%M%S).trace

case $mode in
  sim)
    TAPS=${TAPS:-10}
    SECS=${SECONDS_ARG:-$(( TAPS + 20 ))}
    UDID=$(zsh scripts/sim.sh boot)
    if [ $BUILD = 1 ]; then
      xcodegen generate > /dev/null
      xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration Profile -destination "id=$UDID" \
        -derivedDataPath build/DerivedData build > $OUT/xcodebuild.log 2>&1 || { grep -E 'error' $OUT/xcodebuild.log; exit 1; }
    fi
    xcrun simctl install "$UDID" build/DerivedData/Build/Products/Profile-iphonesimulator/DuoVNC.app
    # Optimized, so the server's own drawing and encoding stay a small part of the click latency.
    swift build -c release --product rfbmock > $OUT/rfbmock-build.log 2>&1 || { cat $OUT/rfbmock-build.log; exit 1; }
    # A throwaway password per run, shared by server and app through the environment only.
    PASS=$(openssl rand -hex 4)
    RFBMOCK_VNC_PASSWORD=$PASS "$(swift build -c release --show-bin-path)/rfbmock" serve --port $PORT_SIM --events $OUT/events.jsonl \
      > $OUT/rfbmock.log 2>&1 &
    MOCK=$!
    cleanup() {
      kill $MOCK 2> /dev/null || true
      xcrun simctl terminate "$UDID" $BUNDLE 2> /dev/null || true
      [ "${PERF_KEEP_BOOTED:-0}" = 1 ] || zsh scripts/sim.sh shutdown
    }
    # The trap covers early exits; after recording, cleanup runs explicitly (zsh skips EXIT traps
    # when errexit leaves from inside a function).
    trap cleanup EXIT
    for i in {1..50}; do grep -q serving $OUT/rfbmock.log 2> /dev/null && break; sleep 0.1; done
    xcrun simctl terminate "$UDID" $BUNDLE 2> /dev/null || true
    PID=$(SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$PORT_SIM SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$PASS \
      xcrun simctl launch "$UDID" $BUNDLE -DuoVNCPerfTaps $TAPS | awk '{ print $NF }')
    echo "recording ${SECS}s (app pid $PID, $TAPS taps)"
    if record "$UDID" "$PID" $SECS; then ok=1; else ok=0; fi
    cleanup; trap - EXIT
    [ $ok = 1 ] || exit 1
    report "$TRACE"
    check_taps
    echo "simulator run: checks the tooling only; not a measurement of the phone" ;;
  device)
    [ -n "$HOST" ] || usage
    DEVICE=${DEVICE:-${DUOVNC_DEVICE:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}$/) { print $i; exit } }')}}
    [ -n "$DEVICE" ] || { echo "no connected phone found; check xcrun devicectl list devices" >&2; exit 1; }
    TAPS=${TAPS:-0}
    SECS=${SECONDS_ARG:-30}
    if [ $BUILD = 1 ]; then
      DUOVNC_CONFIG=Profile DUOVNC_DEVICE=$DEVICE zsh scripts/install-device.sh
    fi
    (
      # Credentials: from the environment, else from the env file; never echoed or put in argv.
      if [ -z "${DUOVNC_USER:-}" ] || [ -z "${DUOVNC_PASS:-}" ]; then
        [ -f "$ENV_FILE" ] || { echo "no DUOVNC_USER / DUOVNC_PASS and no $ENV_FILE" >&2; exit 1; }
        while IFS='=' read -r k v; do
          case $k in DUOVNC_USER|DUOVNC_PASS) typeset -g "$k=$v" ;; esac
        done < "$ENV_FILE"
      fi
      [ -n "${DUOVNC_USER:-}" ] && [ -n "${DUOVNC_PASS:-}" ] || { echo "DUOVNC_USER / DUOVNC_PASS missing" >&2; exit 1; }
      export DEVICECTL_CHILD_DUOVNC_AUTO_HOST=$HOST DEVICECTL_CHILD_DUOVNC_AUTO_PORT=$PORT
      export DEVICECTL_CHILD_DUOVNC_AUTO_USER=$DUOVNC_USER DEVICECTL_CHILD_DUOVNC_AUTO_PASS=$DUOVNC_PASS
      [ -z "$KEY" ] || export DEVICECTL_CHILD_DUOVNC_AUTO_KEY=$KEY
      xcrun devicectl device process launch --device "$DEVICE" --terminate-existing --json-output $OUT/launch.json \
        $BUNDLE -DuoVNCPerfTaps $TAPS > $OUT/launch.log 2>&1 || { cat $OUT/launch.log; exit 1; }
    )
    PID=$(python3 -c '
import json, sys
def find(o):
    if isinstance(o, dict):
        if "processIdentifier" in o: return o["processIdentifier"]
        o = list(o.values())
    if isinstance(o, list):
        for v in o:
            r = find(v)
            if r is not None: return r
print(find(json.load(open(sys.argv[1]))))' $OUT/launch.json)
    trap 'xcrun devicectl device process terminate --device "$DEVICE" --pid $PID > /dev/null 2>&1 || true' EXIT
    if [ $TAPS = 0 ]; then echo "recording ${SECS}s: tap the screen now and then (app pid $PID)"; else echo "recording ${SECS}s (app pid $PID, $TAPS taps)"; fi
    if record "$DEVICE" "$PID" $SECS; then ok=1; else ok=0; fi
    xcrun devicectl device process terminate --device "$DEVICE" --pid $PID > /dev/null 2>&1 || true
    trap - EXIT
    [ $ok = 1 ] || exit 1
    report "$TRACE"
    check_taps ;;
  *)
    usage ;;
esac
