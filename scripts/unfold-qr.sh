#!/bin/zsh
# Run on the Mac you want to add: prints an unfold://add link and draws it as a QR code in the terminal.
# Scan it with the iPhone's Camera, or send the link to the phone, and Unfold opens its add page filled in
# (address, port, user name, computer name and the Mac's screen-sharing key fingerprint; never a password).
#
#   zsh scripts/unfold-qr.sh [--host NAME] [--port N] [--user NAME] [--name TEXT] [--no-fp] [--invert]
#
#   --host    address to put in the link (default: this Mac's Tailscale MagicDNS name, else its 100.x address)
#   --port    Screen Sharing port (default 5900)
#   --user    the Mac account to log in with (default: the user running this)
#   --name    the name shown in Unfold (default: the computer name)
#   --no-fp   leave the fingerprint out (the first connection then asks to trust the key)
#   --invert  for terminals with a light background
#
# Read-only and nothing to install: it only uses what ships with macOS (zsh, plutil, nc, xxd, shasum,
# scutil, osascript) plus the Tailscale app's own CLI. It reads the Tailscale status, the computer and
# user name, and opens one Screen Sharing connection to this Mac that stops after the server sends its
# public key: nothing is logged in, written, installed or changed. Needs Screen Sharing on (and allowed
# for the account you will use) for the fingerprint; without it the link has no fingerprint.
#
# The fingerprint is the SHA-256 of the server's public key (DER SubjectPublicKeyInfo) as sent in the
# Mac-account login (security type 33), the same value Unfold pins on first use.
set -eu

HOST="" PORT=5900 USER_NAME="$(id -un)" NAME="$(scutil --get ComputerName 2>/dev/null || hostname -s)"
WITH_FP=1 INVERT=0
while (( $# )); do
  case "$1" in
    --host) HOST=$2; shift 2 ;;
    --port) PORT=$2; shift 2 ;;
    --user) USER_NAME=$2; shift 2 ;;
    --name) NAME=$2; shift 2 ;;
    --no-fp) WITH_FP=0; shift ;;
    --invert) INVERT=1; shift ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
done
[[ "$PORT" == <1-65535> ]] || { echo "invalid port: $PORT" >&2; exit 2; }

# Address: the MagicDNS name (App Store and standalone Tailscale both ship the CLI in the app bundle; a
# `tailscale` on PATH wins), else the first 100.x address of this Mac.
if [[ -z "$HOST" ]]; then
  TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  command -v tailscale > /dev/null && TS=tailscale
  if [[ -x "$TS" ]] || command -v "$TS" > /dev/null; then
    HOST=$("$TS" status --json 2>/dev/null | plutil -extract Self.DNSName raw -o - - 2>/dev/null || true)
    HOST=${HOST%.}
  fi
  [[ -z "$HOST" ]] && HOST=$(ifconfig | awk '/inet 100\./{ print $2; exit }')
  [[ -z "$HOST" ]] && { echo "no Tailscale name or address found; pass --host" >&2; exit 1; }
fi

# Fingerprint: answer the version with 003.889, then select type 33 and send the public-key request in one
# write (the server drops the connection if they arrive in separate segments), read the reply and hang up.
# Reply: version (12 bytes), type count + types, u32 packet length, 00 01, u32 key length, DER key.
FP=""
if (( WITH_FP )); then
  H=$( (printf 'RFB 003.889\n'; sleep 0.5; printf '\041\000\000\000\012\001\000RSA1\000\000\000\000'; sleep 1.5) \
       | nc -w 3 127.0.0.1 "$PORT" 2>/dev/null | xxd -p | tr -d '\n' || true)
  if [[ ${#H} -gt 26 && ${H:0:8} == 52464220 ]]; then        # "RFB "
    n=$((16#${H:24:2}))
    if [[ ${H:26:$((n * 2))} == *21* ]] && (( n > 0 )); then  # type 33 offered
      o=$((26 + n * 2 + 12))
      k=0
      (( ${#H} >= o + 8 )) && k=$((16#${H:$o:8}))
      o=$((o + 8))
      if (( k > 0 && ${#H} >= o + k * 2 )) && [[ ${H:$o:2} == 30 ]]; then  # a DER SEQUENCE
        FP=$(print -n ${H:$o:$((k * 2))} | xxd -r -p | shasum -a 256 | cut -d' ' -f1)
      fi
    fi
  fi
  [[ -z "$FP" ]] && echo "note: could not read the Screen Sharing key on port $PORT; the link has no fingerprint" >&2
fi

# Percent-encoding and the QR code in JavaScript for Automation: CoreImage draws the code, each terminal
# line shows two rows of modules with half blocks, with the 4-module quiet zone around it. Light modules are printed, so on a dark terminal the
# code reads dark on light; --invert prints the dark modules instead.
osascript -l JavaScript - "$HOST" "$PORT" "$USER_NAME" "$NAME" "$FP" "$INVERT" <<'JS'
ObjC.import("CoreImage"); ObjC.import("AppKit");
function run(a) {
  var e = encodeURIComponent;
  var u = "unfold://add?v=1&host=" + e(a[0]) + "&port=" + a[1] + "&user=" + e(a[2]) + "&name=" + e(a[3]);
  if (a[4]) u += "&fp=" + a[4];
  var f = $.CIFilter.filterWithName("CIQRCodeGenerator");
  f.setValueForKey($(u).dataUsingEncoding($.NSUTF8StringEncoding), "inputMessage");
  f.setValueForKey($("M"), "inputCorrectionLevel");
  var r = $.NSBitmapImageRep.alloc.initWithCIImage(f.outputImage);
  var w = Number(r.pixelsWide), h = Number(r.pixelsHigh), inv = a[5] == "1", out = [];
  function dark(x, y) { return x >= 0 && y >= 0 && x < w && y < h && r.colorAtXY(x, y).redComponent < 0.5; }
  function ink(x, y) { return inv ? dark(x, y) : !dark(x, y); }
  for (var y = -4; y < h + 4; y += 2) {
    var l = "";
    for (var x = -4; x < w + 4; x++) {
      var t = ink(x, y), b = ink(x, y + 1);
      l += t && b ? "█" : t ? "▀" : b ? "▄" : " ";
    }
    out.push(l);
  }
  out.push("", u);
  return out.join("\n");
}
JS
