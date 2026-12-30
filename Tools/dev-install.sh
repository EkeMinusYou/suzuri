#!/bin/bash
# Install a local build directly, independently of release tags and Cask updates.
set -euo pipefail
cd "$(dirname "$0")/.."
export VECLIB_MAXIMUM_THREADS=1
export SUZURI_MODEL="${SUZURI_MODEL:-$PWD/.build/model.gguf}"
export SUZURI_TERMS="${SUZURI_TERMS:-$PWD/.build/terms.sqlite}"
unset SUZURI_VERSION
for asset in "$SUZURI_MODEL" "$SUZURI_TERMS" .build/SKK-JISYO.L .build/COPYING; do
  if [[ ! -s "$asset" ]]; then
    echo "Missing $asset. Run Tools/prepare-assets.sh first." >&2
    exit 1
  fi
done
Tools/build-app.sh
dest="$HOME/Library/Input Methods/Suzuri.app"
if [[ ! -e "$dest" && ! -L "$dest" ]]; then
  exec Tools/install.sh
fi
stage=$(mktemp -d .build/rollback.XXXXXXXX)
ditto .build/Suzuri.app "$stage/Suzuri.app"
Tools/check-app.sh "$stage/Suzuri.app"
nice -n 12 xcrun swift Tools/replace-app.swift "$stage/Suzuri.app" "$dest"
Tools/check-app.sh "$dest"
