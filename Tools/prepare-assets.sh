#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
fetch() {
  if [ ! -f ".build/$1" ]; then
    curl --retry 3 --fail --location --silent --show-error "$2" -o ".build/$1.partial"
    mv ".build/$1.partial" ".build/$1"
  fi
  echo "$3  .build/$1" | shasum -a 256 -c -
}
fetch model.gguf https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf/resolve/3f1dd14ab8e172e9be09ed02b9772678b9b5705a/ggml-model-Q8_0.gguf 47267b1158ef284d6b1229afd96c66ac6e1c520c41f73219792c49c9381df64b
fetch SKK-JISYO.L https://raw.githubusercontent.com/skk-dev/dict/0a164e6b990c5eb5b59eb7d8789f08865dc2f644/SKK-JISYO.L c791f578d1b4040fce282db29bc22b2cc7ea46f83e269fab2e0fa779e2967e40
fetch COPYING https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt edaef632cbb643e4e7a221717a6c441a4c1a7c918e6e4d56debc3d8739b233f6
nice -n 15 swift build -c release -j 2 --product suzuri-dict
nice -n 15 .build/release/suzuri-dict index .build/SKK-JISYO.L .build/terms.sqlite
