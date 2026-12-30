#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
nice -n 10 swift build -c release -j 2 --product SuzuriIME
nice -n 12 swift build -c release -j 2 --product suzuri-dict
nice -n 12 swift build -c release -j 2 --product SuzuriSettings
stage=$(mktemp -d .build/bundle.XXXXXXXX)
dest=.build/Suzuri.app
cleanup() {
  if [ -d "$stage/old.app" ] && [ ! -e "$dest" ]; then
    mv "$stage/old.app" "$dest" || return 1
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
root="$stage/Suzuri.app"
mkdir -p "$root/Contents/MacOS" "$root/Contents/Resources"
cp .build/release/SuzuriIME .build/release/suzuri-dict "$root/Contents/MacOS/"
cp Resources/Info.plist "$root/Contents/"
plutil -lint "$root/Contents/Info.plist"
if [ -n "${SUZURI_MODEL:-}" ]; then
  cp "$SUZURI_MODEL" "$root/Contents/Resources/model.gguf"
  cp docs/inference.md "$root/Contents/Resources/"
fi
resources="$root/Contents/Resources"
cp Resources/Suzuri.tiff "$resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$resources/"
if [ -n "${SUZURI_TERMS:-}" ]; then
  cp "$SUZURI_TERMS" "$resources/terms.sqlite"
  cp .build/SKK-JISYO.L .build/COPYING Sources/SuzuriDictionary/Index.swift "$resources/"
fi
# Relocate the build-time Homebrew dependency before signing the outer bundle.
binary="$root/Contents/MacOS/SuzuriIME"
dependency=$(otool -L "$binary" | awk '/\/libzstd[.0-9]*dylib / {print $1}')
if [ -z "$dependency" ]; then
  echo "Expected a dynamic libzstd dependency" >&2
  exit 1
fi
mkdir -p "$root/Contents/Frameworks"
library="$root/Contents/Frameworks/libzstd.1.dylib"
cp -L "$(pkg-config --variable=libdir libzstd)/libzstd.1.dylib" "$library"
cp "$(pkg-config --variable=prefix libzstd)/LICENSE" "$resources/Zstd-LICENSE"
chmod u+w "$library"
install_name_tool -id @rpath/libzstd.1.dylib "$library"
install_name_tool -change "$dependency" @executable_path/../Frameworks/libzstd.1.dylib "$binary"
helper="$root/Contents/Helpers/SuzuriSettings.app"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
cp Resources/Settings.plist "$helper/Contents/Info.plist"
cp Resources/SuzuriSettings.icns "$helper/Contents/Resources/"
cp .build/release/SuzuriSettings "$helper/Contents/MacOS/"
install_name_tool -change "$dependency" @executable_path/../../../../Frameworks/libzstd.1.dylib "$helper/Contents/MacOS/SuzuriSettings"
if [[ -n "${SUZURI_VERSION:-}" ]]; then
  for plist in "$root/Contents/Info.plist" "$helper/Contents/Info.plist"; do
    plutil -replace CFBundleShortVersionString -string "$SUZURI_VERSION" "$plist"
    plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER:-1}" "$plist"
    plutil -insert LSMinimumSystemVersion -string "26.0" "$plist"
  done
fi
codesign --force --sign - "$library"
codesign --force --sign - "$helper"
codesign --force --sign - "$root/Contents/MacOS/suzuri-dict"
codesign --force --sign - "$root"
Tools/check-app.sh "$root"
if [ -e "$dest" ]; then
  mv "$dest" "$stage/old.app"
fi
mv "$root" "$dest"
