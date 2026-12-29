# 変換候補の比較

`Tools/quality.sh` は実モデルと辞書を使い、学習 DB なしで `Tools/quality.tsv` の 50 例を測定する。各行は直前文脈、読み、期待表記の順。ユーザーの報告例と合成例を含み、同音異義語や表記揺れでも指定した表記だけを正解とする。独立した実利用データではない。先頭、上位 3 件、最初の 9 件、メニュー全体に正解が含まれた件数と、初回を除いた処理時間を記録する。変更前の 95f6028 は順に 42、45、47、48 件だった。

## モデル単体の比較

Swift 版の対象外の重みは開発用の参照実装で比較する。アプリに組み込まない。両モデルとも CPU 1 スレッド、貪欲デコード、文ごとに KV をクリアし、辞書・表記調整・履歴は使わない。以下の手順は docs/inference.md の参照版を .build/ref にビルドした環境で実行する。

```sh
r=$(ghq list -p | grep '/azooKey/llama.cpp$')
b="$PWD/.build/ref/bin"
clang++ -O2 -std=c++17 Tools/compare.cpp -I"$r/include" -I"$r/ggml/include" -L"$b" -Wl,-rpath,"$b" -lllama -o .build/compare
curl -fsSL https://huggingface.co/Miwa-Keita/zenz-v3.2-small-gguf/resolve/ef3e66e3665fe6a19598e6578e9b88a994b647fd/ggml-model-Q5_K_M.gguf -o .build/comparison.gguf
echo '29c223d4c23327b80fd13ebb5ab2555057a46317997d5da391584ffbef0db673  .build/comparison.gguf' | shasum -a 256 -c -
VECLIB_MAXIMUM_THREADS=1 nice -n 12 python3 Tools/compare.py .build/model.gguf .build/comparison.gguf
```

| 重み | 完全一致 | p50 | p95 |
| --- | ---: | ---: | ---: |
| v3.5-xsmall Q8_0 | 41/50 | 6.3 ms | 9.1 ms |
| v3.2-small Q5_K_M | 41/50 | 76.3 ms | 106.9 ms |

手元の Mac で各 1 周の測定。世代、量子化、演算の実装も異なるため規模だけの影響は分離できない。この条件では現行の重みを維持する。
