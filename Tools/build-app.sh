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
resources="$root/Contents/Resources"
if [ -n "${SUZURI_TERMS:-}" ]; then
  cp "$SUZURI_TERMS" "$resources/terms.sqlite"
  cp .build/SKK-JISYO.L .build/COPYING Tools/index-skk.py "$resources/"
else
  rm -f "$resources"/{terms.sqlite,SKK-JISYO.L,COPYING,index-skk.py}
fi
if [ -n "${SUZURI_RULES:-}" ]; then
  cp -L "$SUZURI_RULES" "$resources/kana-rule.conf"
else
  rm -f "$resources/kana-rule.conf"
fi
codesign --force --sign - "$root"
codesign --verify --strict "$root"
