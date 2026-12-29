#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-.build/SuzuriDev.app}
binary="$app/Contents/MacOS/SuzuriIME"
library="$app/Contents/Frameworks/libzstd.1.dylib"
codesign --verify --deep --strict "$app"
for file in "$binary" "$library"; do
  otool -L "$file" | awk 'NR>1 && $1 !~ /^(@executable_path|@rpath|\/System|\/usr\/lib)\// {print "Unexpected dependency: " $1; exit 1}'
done
terms="$app/Contents/Resources/terms.sqlite"
if [ -f "$terms" ]; then
  test "$(sqlite3 -readonly "$terms" 'PRAGMA quick_check')" = ok
  test "$(sqlite3 -readonly "$terms" 'SELECT EXISTS(SELECT 1 FROM terms)')" = 1
fi
VECLIB_MAXIMUM_THREADS=1 nice -n 12 "$binary" --self-check
