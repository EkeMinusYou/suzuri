#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
nice -n 12 swift build -c release -j 2 --product SuzuriIME
nice -n 12 xcrun swiftc -parse-as-library -O -package-name suzuri -I .build/release -I Sources/CZstd $(pkg-config --cflags --libs libzstd) .build/release/Suzuri{Core,Dictionary,History,Zenz,Input}.o Tools/quality.swift -o .build/quality
VECLIB_MAXIMUM_THREADS=1 nice -n 12 .build/quality "$@"
