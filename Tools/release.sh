#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

tag=${1:?Expected vMAJOR.MINOR.PATCH}
[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ && $(uname -m) == arm64 ]] || exit 2
export SUZURI_VERSION=${tag#v}
export SUZURI_MODEL="$PWD/.build/model.gguf" SUZURI_TERMS="$PWD/.build/terms.sqlite"
export VECLIB_MAXIMUM_THREADS=1
unset SUZURI_RULES
Tools/prepare-assets.sh
nice -n 12 swift test -c release -j 2
Tools/build-app.sh
app=.build/Suzuri.app
test -s "$app/Contents/Resources/model.gguf"
test -s "$app/Contents/Resources/terms.sqlite"
for file in LICENSE THIRD_PARTY_NOTICES.md Zstd-LICENSE COPYING SKK-JISYO.L Index.swift; do
  test -s "$app/Contents/Resources/$file"
done
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$SUZURI_VERSION"
mkdir -p .build/dist
name="Suzuri-$SUZURI_VERSION-arm64.zip"
ditto -c -k --keepParent --norsrc "$app" ".build/dist/$name"
check=$(mktemp -d .build/release-test.XXXXXXXX)
trap 'rm -rf "$check"' EXIT
ditto -x -k ".build/dist/$name" "$check"
Tools/check-app.sh "$check/Suzuri.app"
(cd .build/dist && shasum -a 256 "$name" > "$name.sha256")
