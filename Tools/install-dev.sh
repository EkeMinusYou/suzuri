#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app=.build/SuzuriDev.app
dest="$HOME/Library/Input Methods/SuzuriDev.app"
codesign --verify --strict "$app"
if [ -e "$dest" ] || [ -L "$dest" ]; then
  echo "Refusing to replace an existing installation" >&2
  exit 1
fi
mkdir -p "$(dirname "$dest")"
ditto "$app" "$dest"
codesign --verify --strict "$dest"
