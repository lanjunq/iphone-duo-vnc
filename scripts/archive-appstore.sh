#!/bin/zsh
# App Store build: archive the Release configuration, check what is inside, export it. Never submits.
#
#   zsh scripts/archive-appstore.sh check [CONFIG]   # unsigned archive + every check below; needs no account
#   zsh scripts/archive-appstore.sh archive          # signed archive + checks + export to build/export
#   zsh scripts/archive-appstore.sh archive --upload # same, then upload to App Store Connect
#
# `check` runs anywhere: it archives with code signing off, so it covers everything except the signature
# and entitlements. `check Experimental` runs the same checks the other way round (the experiments must
# be there), to show the checks really see them.
#
# `archive` needs a paid Developer Program team in App/Signing.xcconfig (DEVELOPMENT_TEAM, never
# committed), a clean tree on main, and passing tests (`--skip-tests` skips them). It signs automatically
# (`-allowProvisioningUpdates`), checks the signed app too, and exports an .ipa for App Store Connect.
# `--upload` uploads instead, with an App Store Connect API key from the environment: ASC_KEY_PATH (.p8),
# ASC_KEY_ID, ASC_ISSUER_ID. Without one, upload the archive from Xcode's Organizer by hand. Submitting
# for review is done by hand in App Store Connect.
#
# The build number is `git rev-list --count HEAD` (not committed; see project.yml). Uploaded builds are
# logged in local/appstore/builds.log (gitignored); a build number not above the last one is refused.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

# Strings that must not be in the Release binary: experiments (App/README.md, "Experiments") and the
# Debug / Profile launch hooks (App/DebugLaunch.swift). Add an experiment's markers here.
RELEASE_FORBIDDEN=(
  SessionPictureInPicture AVPictureInPictureController experimentPictureInPicture
  MacSoundOutput AudioSessionOwner sound-starts.json
  DUOVNC_AUTO_HOST DUOVNC_AUTO_PASS DUOVNC_GESTURE_SCRIPT DUOVNC_OPEN_URL DuoVNCSampleHosts DuoVNCPerfTaps
)
# Markers an Experimental build must contain (the inverse check).
EXPERIMENT_MARKERS=(SessionPictureInPicture AVPictureInPictureController experimentPictureInPicture
  MacSoundOutput AudioSessionOwner sound-starts.json)

die() { print -u2 "archive-appstore: $*"; exit 1 }
step() { print "== $*" }
fails=0
ok() { print "  ok    $*" }
bad() { print "  FAIL  $*"; fails=$((fails + 1)) }

MODE=${1:-}; shift || true
UPLOAD=0; SKIP_TESTS=0; CONFIG=Release
for a in "$@"; do
  case $a in
    --upload) UPLOAD=1 ;;
    --skip-tests) SKIP_TESTS=1 ;;
    Release|Experimental) CONFIG=$a ;;
    *) die "unknown argument: $a" ;;
  esac
done
[[ $MODE == check || $MODE == archive ]] || die "usage: archive-appstore.sh check [Release|Experimental] | archive [--skip-tests] [--upload]"
[[ $MODE == archive && $CONFIG != Release ]] && die "archive builds Release only"

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
[[ -n $VERSION ]] || die "no MARKETING_VERSION in project.yml"
BUILD=$(git rev-list --count HEAD)
LOG=$ROOT/local/appstore/builds.log

# MARK: preflight

step "preflight ($MODE, $CONFIG $VERSION build $BUILD)"
command -v xcodegen > /dev/null || die "xcodegen not found (brew install xcodegen)"
print "  $(xcodebuild -version | tr '\n' ' ')"
if [[ $MODE == archive ]]; then
  [[ -z $(git status --porcelain) ]] || die "the working tree is not clean"
  [[ $(git rev-parse --abbrev-ref HEAD) == main ]] || die "archive from main only"
  [[ -f App/Signing.xcconfig ]] || die "no App/Signing.xcconfig (copy App/Signing.xcconfig.example)"
  TEAM=$(sed -n 's/^ *DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' App/Signing.xcconfig | head -1)
  [[ -n $TEAM && $TEAM != ABCDE12345 ]] || die "set your team in App/Signing.xcconfig (the example value is not one)"
  if [[ -f $LOG ]]; then
    last=$(awk 'END { print $3 }' "$LOG")
    [[ -z $last ]] || (( BUILD > last )) || die "build $BUILD is not above the last logged build $last"
  fi
  if (( ! SKIP_TESTS )); then
    step "package tests"
    zsh scripts/test.sh > build/archive-tests.log 2>&1 || { tail -20 build/archive-tests.log; die "tests failed (build/archive-tests.log)" }
    ok "scripts/test.sh"
  fi
else
  [[ -z $(git status --porcelain) ]] || print "  note  the working tree is not clean; checking it as it is"
fi

# MARK: archive

mkdir -p build/archives
xcodegen generate --quiet
ARCHIVE=build/archives/Unfold-$VERSION-$BUILD-$CONFIG${${MODE:#archive}:+-unsigned}.xcarchive
rm -rf "$ARCHIVE"
step "archive → $ARCHIVE"
signing=(-allowProvisioningUpdates)
[[ $MODE == check ]] && signing=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration "$CONFIG" -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" -derivedDataPath build/ArchiveData "${signing[@]}" CURRENT_PROJECT_VERSION="$BUILD" archive \
  > build/archive-xcodebuild.log 2>&1 || { grep -E 'error:' build/archive-xcodebuild.log | head -20; die "archive failed (build/archive-xcodebuild.log)" }
ok "archived"

# MARK: checks

APP=$ARCHIVE/Products/Applications/DuoVNC.app
EXT=$APP/PlugIns/UnfoldWidget.appex
[[ -d $APP && -d $EXT ]] || die "no app or widget extension in the archive"
pl() { plutil -extract "$2" raw -o - "$1/Info.plist" 2>/dev/null || true }
has() { python3 -I -c 'import sys; sys.exit(0 if sys.argv[2].encode() in open(sys.argv[1], "rb").read() else 1)' "$1" "$2" }

step "Info.plist"
if [[ $CONFIG == Release ]]; then
  [[ -z $(pl "$APP" UIBackgroundModes) ]] && ok "no UIBackgroundModes" || bad "UIBackgroundModes is declared"
else
  [[ $(plutil -extract UIBackgroundModes json -o - "$APP/Info.plist" 2>/dev/null) == '["audio"]' ]] \
    && ok "UIBackgroundModes is [audio] (experiments)" || bad "Experimental build without the audio background mode"
fi
[[ $(pl "$APP" ITSAppUsesNonExemptEncryption) == false ]] && ok "ITSAppUsesNonExemptEncryption false" || bad "ITSAppUsesNonExemptEncryption missing or not false"
[[ $(pl "$APP" MinimumOSVersion) == 26.0 ]] && ok "MinimumOSVersion 26.0" || bad "MinimumOSVersion is $(pl "$APP" MinimumOSVersion)"
[[ $(plutil -extract UIDeviceFamily json -o - "$APP/Info.plist" 2>/dev/null) == '[1]' ]] && ok "UIDeviceFamily iPhone only" || bad "UIDeviceFamily is not [1]"
for k in CFBundleShortVersionString CFBundleVersion; do
  a=$(pl "$APP" $k); e=$(pl "$EXT" $k)
  [[ $a == "$e" ]] && ok "$k $a (app = widget)" || bad "$k differs: app $a, widget $e"
done
[[ $(pl "$APP" CFBundleShortVersionString) == "$VERSION" ]] || bad "version is not $VERSION"
[[ $(pl "$APP" CFBundleVersion) == "$BUILD" ]] || bad "build number is not $BUILD"

step "privacy manifests"
for b in "$APP" "$EXT"; do
  plutil -lint "$b/PrivacyInfo.xcprivacy" > /dev/null 2>&1 && ok "${b:t}/PrivacyInfo.xcprivacy" || bad "${b:t} has no valid PrivacyInfo.xcprivacy"
done

step "contents of the app binary"
if [[ $CONFIG == Release ]]; then
  for m in $RELEASE_FORBIDDEN; do has "$APP/DuoVNC" "$m" && bad "contains $m" || ok "no $m"; done
else
  for m in $EXPERIMENT_MARKERS; do has "$APP/DuoVNC" "$m" && ok "contains $m" || bad "missing $m"; done
fi

step "icon"
[[ $(sips -g hasAlpha App/Assets.xcassets/AppIcon.appiconset/AppIcon.png | awk '/hasAlpha/ { print $2 }') == no ]] \
  && ok "1024 icon has no alpha channel" || bad "the 1024 icon has an alpha channel"
[[ -f $APP/Assets.car ]] && ok "Assets.car" || bad "no Assets.car"

if [[ $MODE == archive ]]; then
  step "signature and entitlements"
  for b in "$APP" "$EXT"; do
    ent=$(codesign -d --entitlements - --xml "$b" 2>/dev/null | plutil -convert json -o - - 2>/dev/null || true)
    [[ $ent == *'"get-task-allow":false'* || $ent != *get-task-allow* ]] && ok "${b:t} not debuggable" || bad "${b:t} has get-task-allow"
    [[ $ent == *'com.apple.security.application-groups'* ]] && ok "${b:t} has the App Group" || bad "${b:t} lacks the App Group"
  done
fi

(( fails == 0 )) || die "$fails check(s) failed"
print "all checks passed"
[[ $MODE == check ]] && exit 0

# MARK: export (and upload)

OPTS=$(mktemp -t unfold-export).plist
trap 'rm -f "$OPTS"' EXIT
destination=export; auth=()
if (( UPLOAD )); then
  [[ -n ${ASC_KEY_PATH:-} && -n ${ASC_KEY_ID:-} && -n ${ASC_ISSUER_ID:-} ]] \
    || die "--upload needs ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID (or upload from Xcode's Organizer)"
  destination=upload
  auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi
/usr/libexec/PlistBuddy -c "Add :method string app-store-connect" -c "Add :destination string $destination" \
  -c "Add :teamID string $TEAM" -c "Add :signingStyle string automatic" -c "Add :uploadSymbols bool true" \
  -c "Add :manageAppVersionAndBuildNumber bool false" "$OPTS" > /dev/null
step "export ($destination)"
rm -rf build/export
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath build/export -exportOptionsPlist "$OPTS" \
  -allowProvisioningUpdates "${auth[@]}" > build/export-xcodebuild.log 2>&1 \
  || { grep -E 'error' build/export-xcodebuild.log | head -20; die "export failed (build/export-xcodebuild.log)" }
mkdir -p "${LOG:h}"
print "$(date -u +%Y-%m-%dT%H:%MZ) $VERSION $BUILD $(git rev-parse --short HEAD) $destination" >> "$LOG"
(( UPLOAD )) && print "uploaded $VERSION ($BUILD); submit it for review in App Store Connect" \
  || print "exported to build/export; upload it from Xcode's Organizer or rerun with --upload"
