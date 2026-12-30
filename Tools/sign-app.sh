#!/bin/bash
# Sign nested code from the inside out so the outer seal covers every executable.
set -euo pipefail
app=${1:?Expected a staged app}
identity=${2:?Expected a Developer ID Application identity}
options=(--force --sign "$identity" --timestamp --options runtime)
if [[ -n "${3:-}" ]]; then options+=(--keychain "$3"); fi
for path in Contents/Frameworks/libzstd.1.dylib Contents/MacOS/suzuri-dict \
  Contents/Helpers/SuzuriSettings.app .; do
  target="$app/$path"
  codesign "${options[@]}" "$target"
  info=$(codesign -dv --verbose=4 "$target" 2>&1)
  grep -q '^Authority=Developer ID Application:' <<< "$info"
  grep -q '^Timestamp=' <<< "$info"
  grep -q 'flags=.*runtime' <<< "$info"
done
codesign --verify --deep --strict "$app"
