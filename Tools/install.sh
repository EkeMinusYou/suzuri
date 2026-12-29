#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app=.build/Suzuri.app
dest="$HOME/Library/Input Methods/Suzuri.app"
Tools/check-app.sh
if [ -e "$dest" ] || [ -L "$dest" ]; then
  echo "Refusing to replace an existing installation" >&2
  exit 1
fi
mkdir -p "$(dirname "$dest")"
ditto "$app" "$dest"
codesign --verify --deep --strict "$dest"
