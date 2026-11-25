#!/bin/zsh
# A private iPhone Duo simulator for the current worktree, so parallel agents never share one.
#
# The simulator is found by name, never by "booted": the name is "Duo <worktree folder name>"
# (override with DUOVNC_SIM_NAME). It is created on first use with the newest runtime that supports
# the iPhone Duo device type. UDIDs are only printed, never written to a tracked file.
#
#   zsh scripts/sim.sh udid       # find or create the simulator, print its UDID
#   zsh scripts/sim.sh boot       # udid + boot, waits until it has finished booting; prints the UDID
#   zsh scripts/sim.sh shutdown
#   zsh scripts/sim.sh delete
#   zsh scripts/sim.sh name       # print the name only
#
# A booted Duo simulator uses about 2 GB of memory; keep at most 3 booted at once on a 16 GB Mac.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TYPE=com.apple.CoreSimulator.SimDeviceType.iPhone-Duo
NAME=${DUOVNC_SIM_NAME:-"Duo ${ROOT:t}"}

# The shared simulator may be looked up and booted, never shut down or deleted from here.
if [ "$NAME" = "iPhone Duo" ] && [[ "${1:-}" == (shutdown|delete) ]]; then
  echo "refusing to $1 the shared simulator \"iPhone Duo\"" >&2
  exit 1
fi

# Prints the UDID of the device whose name is exactly $NAME, or nothing.
find_udid() {
  xcrun simctl list devices | awk -v name="$NAME" '
    { line = $0; sub(/^ +/, "", line) }
    index(line, name " (") == 1 && match(line, /\([0-9A-F-]{36}\)/) { print substr(line, RSTART + 1, 36); exit }'
}

ensure_udid() {
  local udid
  udid=$(find_udid)
  if [ -z "$udid" ]; then
    # No runtime argument: simctl picks the newest runtime compatible with the device type.
    udid=$(xcrun simctl create "$NAME" "$TYPE")
    echo "created simulator \"$NAME\"" >&2
  fi
  echo "$udid"
}

case "${1:-}" in
  name)
    echo "$NAME" ;;
  udid)
    ensure_udid ;;
  boot)
    udid=$(ensure_udid)
    xcrun simctl bootstatus "$udid" -b > /dev/null
    echo "$udid" ;;
  shutdown)
    udid=$(find_udid)
    if [ -n "$udid" ]; then xcrun simctl shutdown "$udid" 2>/dev/null || true; fi
    ;;
  delete)
    udid=$(find_udid)
    if [ -n "$udid" ]; then xcrun simctl delete "$udid"; fi
    ;;
  *)
    echo "usage: zsh scripts/sim.sh udid|boot|shutdown|delete|name" >&2
    exit 2 ;;
esac
