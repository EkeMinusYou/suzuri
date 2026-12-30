# Suzuri の第三者著作物

Suzuri のコードとサンプル設定は MIT License（LICENSE）。以下の著作物にはそれぞれの利用条件が適用されます。配布アプリ内のファイル名は `Suzuri.app/Contents/Resources/` からの相対パスです。

## リリースに同梱するもの

### Zenz モデル

- 著作者は Miwa-Keita。配布元は [zenz-v3.5-xsmall-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf/tree/3f1dd14ab8e172e9be09ed02b9772678b9b5705a)。
- [Creative Commons Attribution-ShareAlike 4.0 International](https://creativecommons.org/licenses/by-sa/4.0/)。[ライセンス全文](https://creativecommons.org/licenses/by-sa/4.0/legalcode.en)
- `ggml-model-Q8_0.gguf` を `model.gguf` に改名して収録。ファイルの内容は変更していません。

### SKK-JISYO.L

- Copyright (C) 1988–1995, 1997, 1999–2014, SKK Development Team ほか。[原辞書](https://github.com/skk-dev/dict/blob/0a164e6b990c5eb5b59eb7d8789f08865dc2f644/SKK-JISYO.L) の冒頭に著作権者一覧があります。
- [GNU General Public License version 2 or later](https://www.gnu.org/licenses/old-licenses/gpl-2.0.html)（GPL-2.0-or-later）。配布物の `COPYING` に全文を収録しています。
- 2026-12-30、Suzuri プロジェクトが読み・表記・注釈の抽出と逆引き索引の作成を行いました。生成した `terms.sqlite` も同じ条件で配布します。変更していない原辞書 `SKK-JISYO.L` と変換処理 `Index.swift` を同梱します。
- 再生成するには [Suzuri の対応するリリース](https://github.com/EkeMinusYou/suzuri/releases) のソースで `swift run -c release suzuri-dict index SKK-JISYO.L terms.sqlite` を実行してください。入力パスと出力パスは環境に合わせて指定します。

### Zstandard

[Zstandard](https://github.com/facebook/zstd) の libzstd を同梱しています。Copyright (c) Meta Platforms, Inc. and affiliates. All rights reserved. [BSD 3-Clause License](https://github.com/facebook/zstd/blob/dev/LICENSE) の全文と免責事項は、ビルドに使用した配布物の `Zstd-LICENSE` にあります。

## 辞書更新時に端末で取得するもの

標準のリリース ZIP に以下の辞書や統合索引は含まれません。`suzuri-dict update` は上記の SKK-JISYO.L と以下のデータを取得し、ローカルで検索用索引を作成します。生成した索引を再配布する際は、各配布元の条件を確認してください。

| データ | 出典・利用条件 |
| --- | --- |
| SKK-JISYO.wiktionary | [KeenS による変換](https://github.com/KeenS/SKK_JISYO.wiktionary#ライセンス)、[日本語版 Wiktionary](https://ja.wiktionary.org/) の投稿者、[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) |
| Mozc OSS 辞書・接続コスト | [Google Mozc](https://github.com/google/mozc)、[プロジェクトのライセンス](https://github.com/google/mozc/blob/master/LICENSE)、[IPAdic・沖縄辞書を含む辞書固有の表示](https://github.com/google/mozc/blob/master/src/data/dictionary_oss/README.txt) |
| mozcdic-ut-jawiki | [utuhiro78 による変換](https://github.com/utuhiro78/mozcdic-ut-jawiki)、日本語版 Wikipedia の投稿者、[配布元の CC BY-SA 表示](https://github.com/utuhiro78/mozcdic-ut-jawiki#license)、[Wikipedia の再利用条件](https://ja.wikipedia.org/wiki/Wikipedia:ウィキペディアを二次利用する) |

比較用の [llama.cpp](https://github.com/azooKey/llama.cpp) は開発時のみ使用し、アプリに同梱していません。
