#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-.build/Suzuri.app}
binary="$app/Contents/MacOS/SuzuriIME"
library="$app/Contents/Frameworks/libzstd.1.dylib"
codesign --verify --deep --strict "$app"
plist="$app/Contents/Info.plist"
id=com.ekeminusyou.inputmethod.Suzuri
check_property() {
  if [[ "$(plutil -extract "$1" raw "$plist")" != "$2" ]]; then
    echo "Unexpected $1 in $plist" >&2
    exit 1
  fi
}
check_property CFBundleName Suzuri
check_property CFBundleIdentifier "$id"
check_property TISInputSourceID "$id"
check_property TISIconIsTemplate true
menu_icon=$(plutil -extract tsInputMethodIconFileKey raw "$plist")
test -s "$app/Contents/Resources/$menu_icon"
check_property InputMethodConnectionName "${id}_Connection"
test -x "$binary"
test -x "$app/Contents/MacOS/suzuri-dict"
helper="$app/Contents/Helpers/SuzuriSettings.app"
settings="$helper/Contents/MacOS/SuzuriSettings"
test -x "$settings"
icon=$(plutil -extract CFBundleIconFile raw "$helper/Contents/Info.plist")
test -s "$helper/Contents/Resources/$icon"
for file in "$settings" "$binary" "$library" "$app/Contents/MacOS/suzuri-dict"; do
  otool -L "$file" | awk 'NR>1 && $1 !~ /^(@executable_path|@rpath|\/System|\/usr\/lib)\// {print "Unexpected dependency: " $1; exit 1}'
done
for setting in kana-rule.conf config.toml keybindings.toml; do
  if [[ -e "$app/Contents/Resources/$setting" ]]; then
    echo "Unexpected user setting in app bundle: $setting" >&2
    exit 1
  fi
done
terms="$app/Contents/Resources/terms.sqlite"
if [ -f "$terms" ]; then
  test "$(sqlite3 -readonly "$terms" 'PRAGMA quick_check')" = ok
  test "$(sqlite3 -readonly "$terms" 'SELECT EXISTS(SELECT 1 FROM terms)')" = 1
  test "$(sqlite3 -readonly "$terms" 'SELECT EXISTS(SELECT 1 FROM annotations)')" = 1
fi
# Running a quarantined helper can prompt the desktop user even after notarization.
for target in "$app" "$helper" "$settings" "$binary"; do
  if xattr -p com.apple.quarantine "$target" >/dev/null 2>&1; then
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=2 "$app"
    echo "Verified downloaded package without starting its executables"
    exit 0
  fi
done
"$settings" --self-check
VECLIB_MAXIMUM_THREADS=1 nice -n 12 "$binary" --self-check
