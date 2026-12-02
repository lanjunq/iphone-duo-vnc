#!/bin/zsh
# Builds the iOS app (with its widget extension) for the iOS Simulator in each build configuration,
# without signing and without booting a simulator, so it needs no simulator slot. Debug, Profile,
# Experimental and Release compile different code (`#if DEBUG`, `TESTHOOKS`, `EXPERIMENTS`), so a change
# to the app is checked in all four. The builds run one after another (memory), into build/DerivedData-check.
#
#   zsh scripts/build-app.sh                 # Debug, Profile, Experimental and Release
#   zsh scripts/build-app.sh Release         # only the named configurations
#
# After a Debug build it runs scripts/check-strings.sh: every piece of interface text must have its
# Chinese translation.
#
# Exit 0 = every configuration built (and the strings check passed); on failure the errors and the log
# path are printed.
set -u
cd "$(dirname "$0")/.."
configs=("$@")
(( $#configs )) || configs=(Debug Profile Experimental Release)
mkdir -p build
xcodegen generate > /dev/null || { echo "xcodegen failed" >&2; exit 1; }
for config in $configs; do
  log=build/build-app-$config.log
  if xcodebuild -project DuoVNC.xcodeproj -scheme DuoVNC -configuration $config \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData-check \
      CODE_SIGNING_ALLOWED=NO build > $log 2>&1; then
    echo "$config: OK"
  else
    grep -E 'error:' $log | sort -u >&2
    echo "$config: FAILED (log: $log)" >&2
    exit 1
  fi
done
if (( ${configs[(Ie)Debug]} )); then
  zsh scripts/check-strings.sh || exit 1
fi
