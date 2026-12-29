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
VECLIB_MAXIMUM_THREADS=1 nice -n 12 xcrun swift Tools/compare.swift .build/model.gguf .build/comparison.gguf
```

| 重み | 完全一致 | p50 | p95 |
| --- | ---: | ---: | ---: |
| v3.5-xsmall Q8_0 | 41/50 | 6.3 ms | 9.1 ms |
| v3.2-small Q5_K_M | 41/50 | 76.3 ms | 106.9 ms |

手元の Mac で各 1 周の測定。世代、量子化、演算の実装も異なるため規模だけの影響は分離できない。この条件では現行の重みを維持する。

## 変更後の測定

`Tools/quality.sh` は読みが揃ってすぐに候補を要求する。引数に `--staged` を付けるとライブ表示を先に処理してから同じ要求の順位付けを測る。いずれも実際のキーイベント、待機タイマー、IMK、ウィンドウ描画は含まない。

| 処理 | 第一候補 | 上位 3 | 上位 9 | 全候補 | p50 | p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 変更前の一括計算 | 42 | 45 | 47 | 48 | 25.7 ms | 44.3 ms |
| 変更後の即時要求 | 42 | 49 | 49 | 49 | 41.5 ms | 62.9 ms |
| ライブ表示のみ | 42 | — | — | — | 11.1 ms | 18.0 ms |
| ライブ表示後の追加計算 | 42 | 49 | 49 | 49 | 32.1 ms | 44.1 ms |

変更後の両経路で、各例の上位 4 件と期待表記の順位は一致した。「道を」に続く「空ける」は圏外から 2 位、「壁に絵を」に続く「掛ける」は 10 位から 3 位になった。「五十分後」は候補外のまま。候補数を増やすぶん即時要求は遅くなり、入力が止まったときに先読みすることで待ち時間の短縮を図る。実アプリでの遅延や消費電力は別途測定が必要。

## 外部辞書の比較

`Tools/quality.sh --staged` は既定で同梱用の索引を使う。外部辞書を有効にした後、同じ 50 件と追加の辞書用例を次のように比較できる。実際の履歴やアプリの本文は参照しない。

```sh
root="$HOME/Library/Application Support/Suzuri/Dictionaries"
index=$(plutil -extract current.index raw "$root/active.json")
SUZURI_TERMS="$root/$index.sqlite" Tools/quality.sh --staged
SUZURI_CASES=Tools/dictionary-quality.tsv SUZURI_TERMS="$root/$index.sqlite" Tools/quality.sh --staged
```

同梱版と外部版で同じ 50 件を比較した結果、第一候補の一致はともに 42 件、上位 3 件の一致は 49 件から 50 件になった。「五十分後」は外部版で 2 位。追加の 4 件はこの集計に含めていない。特定の入力例に対する回帰テストなので、日常入力全体の精度は示さない。
