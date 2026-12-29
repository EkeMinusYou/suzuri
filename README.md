# Suzuri

macOS 向けのローカル日本語 IME。現在は Apple Silicon 用の開発版。実アプリでの Enter・フォーカス移動・取り消しは未検証。日常の入力ソースを残して試す。

[入力仕様](docs/spec.md) ｜ [技術設計](docs/architecture.md) ｜ [推論照合](docs/inference.md) ｜ [実機テスト](docs/device.md)

## インストールしないテスト

Swift 6.1 以降と pkg-config、libzstd の開発ファイルが必要。Homebrew では pkgconf と zstd に相当する。通常テストは合成打鍵と一時 DB を使う。モデル、通信、個人辞書、入力ソースの登録、実キー送信は不要。

```sh
nice -n 10 swift test -j 2
.build/debug/suzuri path/to/kana-rule.conf kyp '<backspace>' p haameds '<space>' '<next>' '<enter>'
```

CLI の各引数は一まとまりの入力。山括弧は [Action](Sources/SuzuriCore/Editor.swift) の操作名。標準出力に元の打鍵も出るため、評価には架空の文だけを使う。

## 実モデルと開発版アプリ

以下はリポジトリのルートから実行する。最初のスクリプトだけがネットワークを使う。Python 3 の sqlite3 と EUC-JP デコーダーで辞書を索引化する。重みと辞書は .build 以下に置き、Git に追加しない。

```sh
Tools/prepare-assets.sh
export SUZURI_RULES=../dotfiles/macSKK/kana-rule.conf
export SUZURI_MODEL="$PWD/.build/model.gguf"
export SUZURI_TERMS="$PWD/.build/terms.sqlite"
export VECLIB_MAXIMUM_THREADS=1
nice -n 10 swift test -c release -j 2
nice -n 10 .build/release/suzuri "$SUZURI_RULES" githubdepushsuru '<space>'
/usr/bin/time -l nice -n 10 .build/release/evaluate "$SUZURI_MODEL" "$SUZURI_RULES"
Tools/build-app.sh
```

ビルド結果は `.build/SuzuriDev.app`。指定した AZIK ファイルをコピーし、元ファイルには書き込まない。モデル未指定時は辞書と読みだけで動作する。アプリはアドホック署名で、この Mac の Homebrew libzstd に動的リンクする。macOS 13 を最小ターゲットにしているが、手元の libzstd は macOS 27 用で、旧 OS での動作は未確認。

- 重みは Miwa-Keita の [zenz-v3.5-xsmall-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf)（CC BY-SA 4.0、無変更）。参照用 llama.cpp は組み込まない。
- [SKK-JISYO.L](https://github.com/skk-dev/dict/blob/0a164e6b990c5eb5b59eb7d8789f08865dc2f644/SKK-JISYO.L)（SKK Development Team ほか、GPL-2.0-or-later）の読みと表記を検索用 SQLite に変換する。元ファイル、ライセンスと変換スクリプトを開発版に同梱する。送り仮名と注釈の対応は限定的。
- 文章補完は独立した文字 n-gram モデルを使用。短い定型文を中心に学習しており、自由な長文生成には対応しない。

## 開発版設定

任意で `~/.config/suzuri-dev/` に配置する。入力開始時に読み直す。構文エラー時は直前の設定を維持する。設定では TOML のうち、下記形式のテーブル、真偽値、エスケープなしの二重引用符付き文字列、行コメントに対応する。

**config.toml**

```toml
live = true
autoCommit = true
spacing = true
learning = true
completion = true
direct = false
# dictionary = "/absolute/path/to/exported-utf8-skk-dictionary"

[app."com.apple.Terminal"]
learning = false
spacing = false

[symbols]
"!" = "！"
```

**keybindings.toml**

```toml
"ctrl-;" = "abbrev"
[composing]
"ctrl-h" = "backspace"
[selecting]
"ctrl-p" = "previous"
```

共通キーのほか idle / composing / selecting / abbrev / direct を指定できる。[既定値](Sources/SuzuriCore/Settings.swift)も参照。Ctrl+J は常に通過する。kana-rule.conf があれば同梱版より優先し、同じキーは最後の規則を使う。

**保存先** は `~/Library/Application Support/SuzuriDev/history.sqlite`。学習を有効にすると確定した読みや表記、アプリ ID を記録する。差分は Zstd 圧縮、集計は平文で、暗号化はしない。個人辞書の指定は UTF-8 の SKK ファイルからの追加取り込み。参照元を変更しても以前の語は残る。学習だけを消す場合に限り `.build/release/suzuri reset-dev-history` を使う。元の辞書や macSKK のデータは変更しない。
