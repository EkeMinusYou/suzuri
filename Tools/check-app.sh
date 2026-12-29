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
check_property InputMethodConnectionName "${id}_Connection"
test -x "$binary"
test -x "$app/Contents/MacOS/suzuri-dict"
settings="$app/Contents/Helpers/SuzuriSettings.app/Contents/MacOS/SuzuriSettings"
test -x "$settings"
for file in "$settings" "$binary" "$library" "$app/Contents/MacOS/suzuri-dict"; do
  otool -L "$file" | awk 'NR>1 && $1 !~ /^(@executable_path|@rpath|\/System|\/usr\/lib)\// {print "Unexpected dependency: " $1; exit 1}'
done
for setting in kana-rule.conf config.toml keybindings.toml; do
  if [[ -e "$app/Contents/Resources/$setting" ]]; then
    echo "Unexpected user setting in app bundle: $setting" >&2
    exit 1
  fi
done
"$settings" --self-check
terms="$app/Contents/Resources/terms.sqlite"
if [ -f "$terms" ]; then
  test "$(sqlite3 -readonly "$terms" 'PRAGMA quick_check')" = ok
  test "$(sqlite3 -readonly "$terms" 'SELECT EXISTS(SELECT 1 FROM terms)')" = 1
  test "$(sqlite3 -readonly "$terms" 'SELECT EXISTS(SELECT 1 FROM annotations)')" = 1
fi
VECLIB_MAXIMUM_THREADS=1 nice -n 12 "$binary" --self-check
