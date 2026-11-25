#!/bin/zsh
# Screenshot matrix: every fold posture × orientation × screen of the app in demo mode, plus one
# labelled overview image. Output goes to out/screenshots/<label>/ (gitignored): the PNGs, the app's
# layout log for each shot, manifest.tsv and overview.png.
#
# Current limitation: neither simctl nor devicectl can move the iPhone Duo hinge, so the posture is
# changed with the iOS Simulator control tool of the Claude desktop app (set_posture), and the script
# does everything else. A simulator the tool has not used before needs the owner's one-time approval
# in the desktop app. Fixed sequence for an agent:
#
#   zsh scripts/screenshot-matrix.sh prepare [label]   # boot, build Debug, install, freeze status bar
#   set_posture closed                  → zsh scripts/screenshot-matrix.sh shoot closed
#   set_posture half_open, angle 100    → zsh scripts/screenshot-matrix.sh shoot half_open
#   set_posture open                    → zsh scripts/screenshot-matrix.sh shoot open
#   set_posture closed                  (put the hinge back)
#
# Each `shoot` adds its cells and redraws overview.png; the last line it prints is that path.
# `zsh scripts/screenshot-matrix.sh montage` redraws the overview alone.
#
# Settings (environment):
#   DUOVNC_SIM_NAME           simulator name (default: this worktree's own, see scripts/sim.sh)
#   DUOVNC_SHOT_ORIENTATIONS  default "portrait landscape"
#   DUOVNC_SHOT_SCREENS       default "hosts session" (hosts = host list, session = demo desktop + toolbar)
#   DUOVNC_SHOT_NOBUILD=1     prepare: install the existing Debug build instead of building
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BUNDLE=com.lanjunq.duovnc
APP=build/DerivedData/Build/Products/Debug-iphonesimulator/DuoVNC.app
BASE=out/screenshots
ORIENTATIONS=(${=DUOVNC_SHOT_ORIENTATIONS:-portrait landscape})
SCREENS=(${=DUOVNC_SHOT_SCREENS:-hosts session})

udid() { zsh scripts/sim.sh udid; }

# Launch arguments per screen. Debug-only hooks, see App/README.md.
screen_args() {
  case "$1" in
    hosts) echo "" ;;
    session) echo "-DuoVNCDemo" ;;
    *) echo "unknown screen $1" >&2; exit 2 ;;
  esac
}

current_dir() {
  [ -f "$BASE/.current" ] || { echo "run: zsh scripts/screenshot-matrix.sh prepare" >&2; exit 1 }
  cat "$BASE/.current"
}

# Screenshots the display until two consecutive frames are identical (at most ~15 s).
shoot_still() {
  local dev=$1 display=$2 out=$3 prev=$3.prev i
  xcrun simctl io "$dev" screenshot --display="$display" "$prev" > /dev/null 2>&1
  for i in {1..15}; do
    sleep 1
    xcrun simctl io "$dev" screenshot --display="$display" "$out" > /dev/null 2>&1
    if cmp -s "$out" "$prev"; then rm -f "$prev"; return 0; fi
    mv "$out" "$prev"
  done
  mv "$prev" "$out"
  echo "warning: $out never settled" >&2
}

case "${1:-}" in
  prepare)
    label=${2:-$(date +%Y%m%d-%H%M%S)}
    dir="$BASE/$label"
    dev=$(zsh scripts/sim.sh boot)
    if [ -z "${DUOVNC_SHOT_NOBUILD:-}" ]; then
      xcodegen generate > /dev/null
      xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration Debug -destination "id=$dev" \
        -derivedDataPath build/DerivedData build | grep -E 'error:|BUILD' || true
    fi
    xcrun simctl install "$dev" "$APP"
    # Comparable shots: fixed clock, full bars and battery, light system appearance.
    xcrun simctl status_bar "$dev" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
      --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
    xcrun simctl ui "$dev" appearance light
    mkdir -p "$dir"
    printf 'file\tposture\torientation\tscreen\tpoints\tlayout\n' > "$dir/manifest.tsv"
    echo "$dir" > "$BASE/.current"
    echo "$dir"
    ;;
  shoot)
    posture=${2:?usage: shoot closed|half_open|open}
    dir=$(current_dir)
    dev=$(udid)
    # The outer screen is "primary" (1398×2034 px), the inner one "primary-1" (2007×2853 px). The outer
    # one is lit only when closed; half open and open light the inner one.
    case "$posture" in
      closed) display=primary ;;
      *) display=primary-1 ;;
    esac
    # Re-shooting a posture replaces its rows.
    awk -F '\t' -v p="$posture" 'NR == 1 || $2 != p' "$dir/manifest.tsv" > "$dir/manifest.tmp"
    mv "$dir/manifest.tmp" "$dir/manifest.tsv"
    for orientation in $ORIENTATIONS; do
      for screen in $SCREENS; do
        name="$posture-$orientation-$screen"
        rm -f "$dir/$name.log"
        xcrun simctl launch --terminate-running-process --stdout="$PWD/$dir/$name.log" "$dev" $BUNDLE \
          ${=$(screen_args $screen)} -DuoVNCLayoutLog -DuoVNCOrientation $orientation > /dev/null
        sleep 2
        shoot_still "$dev" "$display" "$dir/$name.png"
        w=$(sips -g pixelWidth "$dir/$name.png" | awk '/pixelWidth/ { print $2 }')
        h=$(sips -g pixelHeight "$dir/$name.png" | awk '/pixelHeight/ { print $2 }')
        points="$((w / 3))x$((h / 3))"
        # A black (unlit) display compresses to a few KB.
        if [ $(stat -f %z "$dir/$name.png") -lt 40000 ]; then
          echo "warning: $name.png looks blank; is the hinge really '$posture'?" >&2
        fi
        layout=$(grep '^layout ' "$dir/$name.log" 2>/dev/null | tail -1 | sed 's/^layout //')
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name.png" "$posture" "$orientation" "$screen" "$points" "$layout" \
          >> "$dir/manifest.tsv"
        echo "$name: $points pt" >&2
      done
    done
    xcrun simctl terminate "$dev" $BUNDLE 2>/dev/null || true
    xcrun swift scripts/screenshot-montage.swift "$dir"
    ;;
  montage)
    xcrun swift scripts/screenshot-montage.swift "$(current_dir)"
    ;;
  *)
    sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
    exit 2 ;;
esac
