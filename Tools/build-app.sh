#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
nice -n 10 swift build -c release -j 2 --product SuzuriIME
root=.build/SuzuriDev.app
mkdir -p "$root/Contents/MacOS" "$root/Contents/Resources"
cp .build/release/SuzuriIME "$root/Contents/MacOS/"
cp Resources/Info.plist "$root/Contents/"
plutil -lint "$root/Contents/Info.plist"
if [ -n "${SUZURI_MODEL:-}" ]; then
  cp "$SUZURI_MODEL" "$root/Contents/Resources/model.gguf"
  cp docs/inference.md "$root/Contents/Resources/"
else
  rm -f "$root/Contents/Resources/model.gguf"
fi
codesign --force --sign - "$root"
codesign --verify --strict "$root"
