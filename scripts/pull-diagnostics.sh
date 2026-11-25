#!/bin/zsh
# Copies the app's picture diagnostics (the last few hundred events from connecting to a picture on
# screen; see spec/session-and-input-pacing.md) off a connected iPhone, without sudo and without
# reinstalling the app. Needs the phone connected (cable or the same network, paired with this Mac),
# unlocked, and a build installed from this Mac (scripts/install-device.sh), whose container
# devicectl may read.
#
#   zsh scripts/pull-diagnostics.sh                  # the first connected physical device
#   DUOVNC_DEVICE=<udid> zsh scripts/pull-diagnostics.sh
#   zsh scripts/pull-diagnostics.sh --out DIR        # default: local/diagnostics (gitignored)
#
# Prints the path of the copy and its last 40 lines. The file holds no host names, addresses, user
# names, picture content or typed text.
set -eu
cd "$(dirname "$0")/.."
OUT=local/diagnostics
[ "${1:-}" = --out ] && { OUT=$2; shift 2; }
DEVICE=${DUOVNC_DEVICE:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}$/) { print $i; exit } }')}
if [ -z "$DEVICE" ]; then
  echo "No physical device found. Check: xcrun devicectl list devices" >&2
  exit 1
fi
SOURCE="Library/Application Support/DuoVNC/picture-diagnostics.log"
mkdir -p "$OUT"
DEST="$OUT/picture-$(date '+%Y-%m-%d-%H%M%S').log"
if ! xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
    --domain-identifier com.lanjunq.duovnc --source "$SOURCE" --destination "$DEST" > "$OUT/.devicectl.log" 2>&1; then
  cat "$OUT/.devicectl.log" >&2
  echo "Copy failed. Is the phone unlocked, and has the app (a build with diagnostics) run a session yet?" >&2
  exit 1
fi
rm -f "$OUT/.devicectl.log"
echo "$DEST ($(wc -l < "$DEST" | tr -d ' ') lines)"
tail -n 40 "$DEST"
