#!/bin/bash
# Run the local reference suite without launching an input method or installing it.
set -euo pipefail
cd "$(dirname "$0")/.."
export SUZURI_MODEL=${SUZURI_MODEL:-"$PWD/.build/model.gguf"}
export SUZURI_TERMS=${SUZURI_TERMS:-"$PWD/.build/terms.sqlite"}
export SUZURI_RULES=${SUZURI_RULES:?"Set SUZURI_RULES to the reference AZIK file"}
export VECLIB_MAXIMUM_THREADS=1
for asset in "$SUZURI_MODEL" "$SUZURI_TERMS" "$SUZURI_RULES" .build/SKK-JISYO.L .build/COPYING; do
  if [[ ! -f "$asset" || ! -s "$asset" || ! -r "$asset" ]]; then
    echo "Missing or unreadable asset: $asset" >&2
    exit 1
  fi
done
nice -n 12 swift test -c release -j 2
nice -n 12 swift build -c release -j 2 --product evaluate
/usr/bin/time -l nice -n 12 .build/release/evaluate "$SUZURI_MODEL" "$SUZURI_RULES" --check
nice -n 12 xcrun swiftc -parse-as-library Sources/SuzuriIME/{InputPanel,CandidateView}.swift Tools/check-panels.swift -o .build/check-panels
.build/check-panels
Tools/build-app.sh
Tools/check-app.sh
