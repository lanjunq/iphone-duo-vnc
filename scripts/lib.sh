# Shared steps of the simulator scripts (oracle.sh, gesture-regression.sh, perf.sh,
# screenshot-matrix.sh, background-release.sh, background-return.sh). Source it from the repo root:
# `source scripts/lib.sh`.
#
#   sim_claim [PID]       take this worktree's simulator, or stop with a clear message if another run
#                         holds it (one run per worktree at a time; other worktrees have their own)
#   sim_boot              boot this worktree's simulator (scripts/sim.sh); sets UDID
#   app_build CONFIG LOG  xcodegen + xcodebuild CONFIG for $UDID into build/DerivedData
#   app_install CONFIG    install that build on $UDID
#   rfbmock_build DIR [release]   sets RFBMOCK to the binary (build log in DIR)
#   rfbmock_start DIR EVENTS [SERVE_ARGS...]   serve on a free port with a throwaway VNC password
#                         (extra `rfbmock serve` options after EVENTS); sets RFBMOCK_PID and RFBMOCK_PORT and
#                         exports the SIMCTL_CHILD_DUOVNC_AUTO_* variables so the next `simctl launch`
#                         auto-connects to it
#   lib_cleanup [KEEP_BOOTED]     stop that rfbmock, terminate the app, shut the simulator down
#                         unless KEEP_BOOTED is 1, release the claim
#
# The functions return non-zero instead of exiting: zsh skips EXIT traps when errexit leaves from
# inside a function, so callers write `fn || die ...`.
BUNDLE=com.lanjunq.duovnc
SIM_LOCK=build/sim.lock
UDID="" RFBMOCK="" RFBMOCK_PID="" RFBMOCK_PORT=""

# The claim is a file holding "PID description", created atomically; a claim whose process is gone
# is stale and taken over. oracle.sh hands its claim to the rfbmock it leaves running.
sim_claim() {
  local owner=${1:-$$} held try hint
  mkdir -p build
  for try in 1 2; do
    if ( set -C; echo "$owner ${ZSH_ARGZERO:t}" > $SIM_LOCK ) 2> /dev/null; then return 0; fi
    held=$(cat $SIM_LOCK 2> /dev/null) || continue
    if [ "${held%% *}" = "$owner" ] || [ "${held%% *}" = $$ ]; then
      echo "$owner ${ZSH_ARGZERO:t}" > $SIM_LOCK; return 0
    fi
    if kill -0 "${held%% *}" 2> /dev/null; then
      hint="wait for it to finish"
      [ "${held#* }" = oracle.sh ] && hint="stop it with: zsh scripts/oracle.sh down"
      echo "this worktree's simulator is in use (pid ${held%% *}: ${held#* }); one run per worktree at a time, $hint" >&2
      return 1
    fi
    rm -f $SIM_LOCK
  done
  return 1
}

sim_release() {
  local held
  held=$(cat $SIM_LOCK 2> /dev/null) || return 0
  case ${held%% *} in $$|$RFBMOCK_PID) rm -f $SIM_LOCK ;; esac
}

sim_boot() {
  UDID=$(zsh scripts/sim.sh boot) || return 1
  echo "simulator \"$(zsh scripts/sim.sh name)\" booted" >&2
}

app_build() {
  local config=$1 log=$2
  mkdir -p "${log:h}"
  xcodegen generate > /dev/null || { echo "xcodegen failed" >&2; return 1; }
  xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration "$config" -destination "id=$UDID" \
    -derivedDataPath build/DerivedData build > "$log" 2>&1 \
    || { grep -E 'error' "$log" >&2; echo "app build failed (log: $log)" >&2; return 1; }
}

app_install() {
  xcrun simctl install "$UDID" "build/DerivedData/Build/Products/$1-iphonesimulator/DuoVNC.app" \
    || { echo "install failed" >&2; return 1; }
}

rfbmock_build() {
  local dir=$1 flags=()
  [ "${2:-}" = release ] && flags=(-c release)
  swift build $flags --product rfbmock > $dir/rfbmock-build.log 2>&1 \
    || { cat $dir/rfbmock-build.log >&2; echo "rfbmock build failed" >&2; return 1; }
  RFBMOCK="$(swift build $flags --show-bin-path)/rfbmock"
}

# rfbmock picks a free port itself and prints it. (Picking one here and handing it over raced with the
# simulator's own connections, which could take the port in between: the listener then waited forever.)
# rfbmock writes "starting" when its code begins to run and one line per listener state change, and
# this function stamps the launch time into the log, so a slow start shows which part was slow:
# launch -> starting (the process itself) or starting -> ready (the listener). If rfbmock dies or
# does not print "serving" within 60 s, it is stopped and started once more.
rfbmock_start() {
  local dir=$1 events=$2 pass attempt i
  shift 2
  pass=$(openssl rand -hex 4)
  : > $dir/rfbmock.log
  for attempt in 1 2; do
    echo "lib: launching rfbmock at $(date '+%H:%M:%S') (attempt $attempt)" >> $dir/rfbmock.log
    RFBMOCK_VNC_PASSWORD=$pass nohup "$RFBMOCK" serve --port 0 --events "$events" "$@" >> $dir/rfbmock.log 2>&1 &!
    RFBMOCK_PID=$!
    for i in {1..600}; do
      grep -q 'rfbmock: serving' $dir/rfbmock.log 2> /dev/null && break
      kill -0 $RFBMOCK_PID 2> /dev/null || break
      sleep 0.1
    done
    RFBMOCK_PORT=$(sed -nE 's/.*serving .* on 127\.0\.0\.1:([0-9]+) .*/\1/p' $dir/rfbmock.log | head -1)
    [ -n "$RFBMOCK_PORT" ] && break
    if kill -0 $RFBMOCK_PID 2> /dev/null; then
      echo "lib: still not listening after 60 s at $(date '+%H:%M:%S'); stopping rfbmock" >> $dir/rfbmock.log
      kill $RFBMOCK_PID 2> /dev/null
    else
      echo "lib: rfbmock exited at $(date '+%H:%M:%S')" >> $dir/rfbmock.log
    fi
    RFBMOCK_PID=""
  done
  if [ -z "$RFBMOCK_PORT" ]; then
    cat $dir/rfbmock.log >&2
    echo "rfbmock did not start, twice (log: $dir/rfbmock.log)" >&2
    return 1
  fi
  [ $attempt = 1 ] || echo "rfbmock started on the second attempt (log: $dir/rfbmock.log)" >&2
  export SIMCTL_CHILD_DUOVNC_AUTO_HOST=127.0.0.1 SIMCTL_CHILD_DUOVNC_AUTO_PORT=$RFBMOCK_PORT \
    SIMCTL_CHILD_DUOVNC_AUTO_VNC_PASS=$pass
}

lib_cleanup() {
  [ -n "$RFBMOCK_PID" ] && kill $RFBMOCK_PID 2> /dev/null
  if [ -n "$UDID" ]; then
    xcrun simctl terminate "$UDID" $BUNDLE > /dev/null 2>&1
    [ "${1:-0}" = 1 ] || zsh scripts/sim.sh shutdown
  fi
  sim_release
  return 0
}
