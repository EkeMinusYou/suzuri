# Swift 推論の照合

Miwa-Keita [zenz-v3.5-xsmall-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf/tree/3f1dd14ab8e172e9be09ed02b9772678b9b5705a) の ggml-model-Q8_0.gguf（CC BY-SA 4.0、無変更）を別途用意する。SHA-256 は `47267b1158ef284d6b1229afd96c66ac6e1c520c41f73219792c49c9381df64b`。全バイトを照合してテンソル配置も固定する。GGUF は出力用の別テンソルを含まず、入力埋め込みを共有する。

[参照版](https://github.com/azooKey/llama.cpp/commit/1d50055985c521dde0d784f042b8fbc5fcd6958e) を GGML_METAL=OFF でビルドし、Tools/reference.cpp を include と ggml/include、libllama に対してコンパイルする。引数は重みとプロンプト。文脈があれば U+EE02 と直近の文脈を先頭に付け、U+EE00、カタカナ読み、U+EE01 を連結する。BOS なし、EOS 3。CPU 1 スレッド、1 トークンずつ投入する。一括投入では「ハシ」の先頭 logit が参照版だけでも 15.482 → 13.669 に変わる。

```sh
export SUZURI_MODEL="$PWD/.build/model.gguf" VECLIB_MAXIMUM_THREADS=1
nice -n 10 swift test -c release -j 2 --filter serialReference
/usr/bin/time -l nice -n 10 .build/release/zenzbench "$SUZURI_MODEL"
```

ZenzTests.swift に全入力 ID と貪欲出力 ID、各時点の最大 logit を固定。ID は完全一致、量子化・積和の丸めを含む最大 logit の絶対差は 0.2 未満とする。全語彙の誤差保証ではない。arm64、Swift 6.4.4 の初回測定は読み込み 75.5 ms、3 文を順に 10 周して p50 14.6 ms、p95 19.8 ms、最大 RSS 125 MB。モデルの取得は起動処理に含めない。

## エディタを含む測定

2026-12-30、上記の Mac で README の evaluate を Release 実行した。カスタム AZIK、SKK-JISYO.L の索引、一時 SQLite DB を使用。評価対象の入力と期待値は Sources/evaluate/main.swift にある。

| セット | 第一候補の完全一致 | 候補内の完全一致 |
| --- | ---: | ---: |
| 仕様と参照例 | 15 / 15 | 15 / 15 |
| 追加の短文・文脈・混在例 | 18 / 20 | 20 / 20 |

追加例では「朝ご飯を食べる」が 3 位、「メガネを」の後の「掛ける」が 4 位。期待する表記は一例で、表記揺れも不一致に数える。cp と cd の読み優先、短い英単語と助詞の境界など、この評価に基づく修正を含む。独立した実利用データに対する精度ではない。

モデル読み込み後、kyphaameds と osewani を交互に 3 周、合成打鍵 51 回それぞれについて編集開始から予測を適用して表示用の文字列を得るまでを計測した。補完なしは p50 3.91 ms / p95 8.65 ms、補完ありは p50 3.56 ms / p95 8.83 ms。最大 RSS は約 135 MB。IMK のイベント配送、入力をまとめるための 24 ms 待機、アプリでの描画は含まない。短い系列での単発測定なので、長文や他アプリとの競合時の上限は示さない。

長文については同じ evaluate 内で次の 2 通りを測った。比較元は各変更の直前に同じ入力を使った測定で、いずれも単発の実行結果。

- 512 打鍵相当の混在文で移動・削除・再入力を行う同期編集の中央値は 43.91 ms から 1.39 ms に短縮。表示の検査値はともに 101148。モデル推論は含まない。
- 「資料を確認して、変更を保存してから、テストを実行して、GitHub で」に相当する入力に pushsuru を追加。文節再利用後の最初の打鍵は 87.26 ms、残り 7 打鍵の中央値は 7.82 ms。再利用前の残り 7 打鍵は中央値 98.55 ms。最終表示はいずれも「資料を確認して、変更を保存してから、テストを実行して、GitHub で push する」。

一括検証でビルドに続けて再測定した際には、短文の p95 が補完なし 169.01 ms、補完あり 39.42 ms まで伸びた。同じ実行ファイルで単独実行を 2 回繰り返した結果は、補完なし 9.18 / 10.56 ms、補完あり 8.94 / 10.55 ms。変換結果はすべて基準を満たした。遅延のばらつきの原因は未特定。実アプリでの負荷と表示遅延の確認が残る。
