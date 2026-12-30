# Suzuri

macOS 向けのローカル日本語 IME。現在は Apple Silicon 用の開発版。実アプリでの Enter・フォーカス移動・取り消しは未検証。日常の入力ソースを残して試す。

[入力仕様](docs/spec.md) ｜ [技術設計](docs/architecture.md) ｜ [推論照合](docs/inference.md) ｜ [実機テスト](docs/device.md)

## Homebrew でインストール

Apple Silicon、macOS 26 以降。非公開の [専用 Tap](https://github.com/EkeMinusYou/homebrew-suzuri) と Suzuri の読み取り権限、GitHub CLI の認証、GitHub 用 SSH の設定が必要。

```sh
brew tap EkeMinusYou/suzuri git@github.com:EkeMinusYou/homebrew-suzuri.git
HOMEBREW_GITHUB_API_TOKEN="$(gh auth token)" brew install --cask EkeMinusYou/suzuri/suzuri
```

手動版がある場合は、別の入力ソースに切り替え、既存の `~/Library/Input Methods/Suzuri.app` を退避してから実行する。インストール後は [かな規則を設定](#設定) し、必要に応じてログインし直して入力ソースに Suzuri を追加する。アドホック署名で Apple の公証は受けていないため、macOS が起動を制限する場合がある。更新は `brew update` の後、同じ環境変数を指定して `brew upgrade --cask EkeMinusYou/suzuri/suzuri` を実行する。

[Release](.github/workflows/release.yml) は `v0.1.0` 形式のタグの push で起動する。検証済み ZIP と SHA-256 を GitHub Releases に配置し、実際のアセットを Homebrew でテストしてから Tap を更新する。Tap への書き込みには専用の Deploy Key を Actions Secret `TAP_DEPLOY_KEY` として使用する。手動実行は既定で検証のみ。`tap_only` を選ぶと main から最新リリースの Cask 更新だけを再実行できる。

## 入力の基本

| 打鍵 | 動作 |
| --- | --- |
| `yorosikune` | 「よろしくね」。完成したかなを順に確定。推論や学習は行わない |
| `:kyphaameds` → Enter | 指定した範囲だけライブ変換して「今日は雨です」を確定 |
| `:kyp` → 今日 → Backspace | 「今」を残す |
| `:kuro-mf` → Space | 「クローム」「Chrome」を候補に表示 |
| `:ka:ku` | `▽か*` に続いて「く」が完成すると「書く」などの候補選択へ進む |
| `:kyp@` | 読み全体を「キョウ」で確定して通常のかな入力に戻る |
| `:kyp` → Space | 「きょう」の候補を開く |
| `/GitHub` → Enter | 「GitHub」をそのまま確定してかな入力に戻る |
| `::` / `z/` | 「:」 / 「・」 |

通常入力では完成したかなが既に確定しているので、Enter は改行・送信になる。未確定の読みが残る場合は Enter で確定する。変換開始は右親指の `:` を1回押す。変換中と Abbrev 中は ▽、候補選択中は ▼ が付き、確定時に消える。Abbrev 中は入力位置の近くに `ABC` と表示する。英字を消し切ってからもう一度 Backspace を押すと直前のモードに戻る。変換の開始文字は config.toml の conversionKey、一時英数入力は keybindings.toml の abbrev で変更する。live を false にすると指定範囲でも Space まで読みを表示する。

Suzuri 内で英数（英数キーまたは Shift+F10）とひらがな（かなキーまたは Shift+F8）を切り替えると、入力位置に「A」または「あ」が約 0.7 秒表示される。次の入力で表示は消える。macOS の入力ソース切り替えには反応しない。

## Abbrev と単語登録

ひらがなモードでは `/`、英数モードでは `Ctrl+;` で Abbrev に入る。英数モードの `/` はそのまま入力できる。

| 操作 | 結果 |
|---|---|
| `/apple` → Space | 「アップル」「Ａｐｐｌｅ」などを辞書から検索する |
| Tab / Shift+Tab | 入力した英字から始まる見出しを順送り・逆送りする |
| Shift+Space | 半角スペースを入力する |
| Enter | 見出しのまま、または選択した候補を確定する。変換範囲内ならその位置に取り込む |
| Esc | 候補選択中なら見出しに戻る。見出し入力中なら Abbrev を取り消す |

`spacing = true` の場合、通常入力で「これは」を打ち、`/GitHub` → Enter のあとに「で」と続けると「これは GitHub で」になる。直前の確定位置から入力が続いていることを確認できたときだけ空白を補う。

通常変換と Abbrev では、最後の候補でもう一度 Space を押すと単語登録に入る。変換候補がないときは最初の Space で登録欄が開く。通常変換では AI や辞書が出した表記も候補に含む。

1. `[登録：よみ]` に続けて登録したい表記を入力する。通常どおり `:` からの変換や `/` からの英字入力も使える。
2. 変換中なら先に Enter で表記を決める。登録欄に戻って Enter で保存し、本文に挿入する。登録欄で Esc を押すと読み入力に戻る。登録欄が空なら Enter でも戻れる。
3. 送り仮名を指定した場合は語幹のみを登録する。たとえば `[登録：か*く]` に「書」を登録すると「書く」として確定する。
4. 登録中にも別の単語を登録できる。`[[登録：よみ]]` のように括弧が増え、内側で登録した表記は外側の登録欄に入る。

登録先は Suzuri のローカル個人辞書。学習を無効にしても明示的な登録は保存され、履歴のリセット後も残る。読み込み元の辞書や dotfiles には書き込まない。

## インストールしないテスト

Swift 6.1 以降と pkg-config、libzstd の開発ファイルが必要。Homebrew では pkgconf と zstd に相当する。通常テストは合成打鍵と一時 DB を使う。モデル、通信、個人辞書、入力ソースの登録、実キー送信は不要。

```sh
nice -n 10 swift test -j 2
.build/debug/suzuri path/to/kana-rule.conf :kyp '<backspace>' haameds '<space>' '<next>' '<enter>'
```

CLI の各引数は一まとまりの入力。山括弧は [Action](Sources/SuzuriCore/Editor.swift) の操作名。標準出力に元の打鍵も出るため、評価には架空の文だけを使う。

## 実モデルと Suzuri.app

以下はリポジトリのルートから実行する。最初のスクリプトだけがネットワークを使う。Swift 製の `suzuri-dict`で辞書を索引化する。重みと辞書は .build 以下に置き、Git に追加しない。

```sh
Tools/prepare-assets.sh
export SUZURI_RULES=../dotfiles/macSKK/kana-rule.conf
export SUZURI_MODEL="$PWD/.build/model.gguf"
export SUZURI_TERMS="$PWD/.build/terms.sqlite"
export VECLIB_MAXIMUM_THREADS=1
nice -n 10 swift test -c release -j 2
nice -n 10 .build/release/suzuri "$SUZURI_RULES" ':/GitHub' '<enter>' 'de/push' '<enter>' suru '<space>'
/usr/bin/time -l nice -n 10 .build/release/evaluate "$SUZURI_MODEL" "$SUZURI_RULES"
Tools/build-app.sh
Tools/check-app.sh
```

資材を用意して SUZURI_RULES を設定した後は `Tools/verify-release.sh` で Release テスト、実モデル評価、アプリ作成と検査を一括実行できる。通常入力の 2 件が一致しない場合、変換の第一候補が仕様例 13 件、追加例 18 件を下回る場合、候補内に正解がない場合、長文の最終表示が変わった場合はアプリ作成前に停止する。処理時間は記録のみ。インストールや入力ソースの操作は行わない。

ビルド結果は `.build/Suzuri.app`。SUZURI_RULES はテストと評価用。アプリには個人設定を含めない。モデル未指定時は辞書と読みだけで動作する。ビルド時に libzstd とライセンスを同梱し、アドホック署名とオフライン検査が成功してからビルド結果を置き換える。check-app.sh で再検査できる。macOS 13 を最小ターゲットにしているが、手元の libzstd は macOS 27 用で、旧 OS での動作は未確認。

- 重みは Miwa-Keita の [zenz-v3.5-xsmall-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf)（CC BY-SA 4.0、無変更）。参照用 llama.cpp は組み込まない。
- [SKK-JISYO.L](https://github.com/skk-dev/dict/blob/0a164e6b990c5eb5b59eb7d8789f08865dc2f644/SKK-JISYO.L)（SKK Development Team ほか、GPL-2.0-or-later）の読みと表記を検索用 SQLite に変換する。元ファイル、ライセンスと索引生成用の Swift ソースを Suzuri.app に同梱する。送り仮名の対応は限定的。

## 標準辞書の更新

アプリ同梱の SKK-JISYO.L を予備にし、更新版を `~/Library/Application Support/Suzuri/Dictionaries/` に保存する。更新後は次の変換開始時に自動で読み替える。個人辞書、学習履歴、モデル、AZIK 設定には触れない。

外部版は [SKK-JISYO.L](https://github.com/skk-dev/dict) に次の辞書を加えたローカル索引（約 290 MiB）。更新には macOS の curl と bzip2 を使う。更新中は一時ファイル、更新後は直前の索引の分も空き容量が必要になる。

- [SKK-JISYO.wiktionary](https://github.com/KeenS/SKK_JISYO.wiktionary) の一般語と送り仮名付き見出しを統合する。
- [Mozc OSS](https://github.com/google/mozc/tree/master/src/data/dictionary_oss) の語を検索し、単語コストと接続コストから複数語の候補も作る。
- [Mozc UT jawiki](https://github.com/utuhiro78/mozcdic-ut-jawiki) の見出しを文中でも検索する。直前に Suzuri で確定した文字列が見出しの前半と一致し、境界のひらがなと入力した読みが合う場合は残りの表記も候補にする。

インストール後、ターミナルで次の変数を設定する。開発中は `dict=.build/release/suzuri-dict` でもよい。

```sh
dict="$HOME/Library/Input Methods/Suzuri.app/Contents/MacOS/suzuri-dict"
```

| 操作 | コマンド |
|---|---|
| 選択中と前回の辞書を確認 | `"$dict" status` |
| GitHub の公開版を確認 | `"$dict" check` |
| 外部辞書を作成・更新 | `"$dict" update` |
| 前回の辞書と入れ替え | `"$dict" rollback` |
| 同梱版に戻す | `"$dict" bundled` |
| 毎月 1 日正午の自動更新を登録 | `"$dict" monthly-on` |
| 自動更新の登録解除 | `"$dict" monthly-off` |

初回の `check` は外部版を取得可能と表示する。自動更新は既定で無効。登録時のツールの絶対パスをユーザーの LaunchAgent が参照するので、移動する場合は登録し直す。自動更新を有効にしたまま手動で戻すと次回の更新で公開版が再適用される。辞書取得の通信は更新ツールの `check` と `update` のみ。変換と推論はオフラインで動作する。

## 確定と候補の選択

変換中に `/` を押すと、その位置から次の Enter まで英字・記号・空白を保護する。その Enter で元の変換範囲に戻り、最後にもう一度 Enter で全体を確定する。例として `:/GitHub` → Enter → `de/push` → Enter → `suru` → Enter で「GitHub で push する」が入力できる。

変換中に Space で候補を開く。1 ページに最大 9 件を表示し、選択行を強調する。ページ番号は複数ページある場合だけ表示する。Space / Ctrl+N で次、小文字の x / Ctrl+P で前の候補へ移動する。数字の 1〜9 または Enter で候補を確定する。次の文字を打っても選択中の候補が確定し、通常入力に戻る。Esc で候補を閉じて読みへ戻り、もう一度 Esc で変換を取り消す。

変換範囲の入力に合わせて直ちにライブ表示を更新し、推論後 150ms 入力が止まると複数候補を先読みする。Space では待機を省き、順位が決まってから候補を開く。待機中の Space は次候補への移動として扱う。Enter は表示中の本文を確定する。推論失敗時や Space から 500ms 経っても結果が届かない場合は辞書候補を使う。

候補を選ぶと横に読みと説明が出る。個人辞書と SKK-JISYO.L の注釈（表記の後の `;` 以降）、macOS のシステム辞書の語義を端末内で検索する。文全体の候補では先頭候補と異なる語を優先する。説明がない場合はパネルを表示しない。長い説明はスクロールできる。個人辞書は設定画面または config.toml の dictionary で指定したファイルから取り込む。

## 辞書の操作と設定画面

入力メニューの「Suzuri 設定…」を開く。「入力」で指定した項目だけがファイル設定より優先される。「ファイルに従う」で解除できる。設定を保存すると次の入力から約1秒以内に読み直す。GUI の設定は `~/Library/Application Support/Suzuri/preferences.json` に保存する。

| 操作 | 動作 |
| --- | --- |
| 通常変換中の Tab / Shift+Tab | 入力した読みで始まる辞書見出しを順送り・逆送りする。補完がない場合はアプリに渡す |
| 登録欄で Ctrl+Y | クリップボードから1行のテキストを貼り付ける |
| 個人辞書の候補で Shift+X | `yes` と Enter で削除する。Esc で中止する |
| 入力メニューの「単語登録を取り消す」 | 直近の登録から最大5件を表示する。選んだ語を個人辞書から削除する |
| 文字列を選択して Ctrl+/ | 個人辞書、追加辞書、SKK、Mozc、jawiki の索引で読みを逆引きする。Esc で元に戻す |
| 読みの末尾で `>` | 接頭辞を変換する。候補選択中の `>` はその候補を確定し、続けて接尾辞を入力する |
| 「きょう」「あした」「きのう」などを変換 | 日付も候補に追加する。書式は「入力」で変更できる |
| 数字を含む読みを変換 | SKK の `#0`、`#1`、`#2`、`#3`、`#8`、`#9` に対応する |

「辞書」→「読み込む…」で SKK 形式の辞書ファイルを選択する。読み・表記が一致する既存の語と注釈は維持する。送り仮名ブロックはその送りを含む完全形として取り込む。読み込みは UTF-8 と EUC-JP、書き出しは UTF-8。削除の対象は個人辞書で、同じ表記が標準辞書やモデルから出ることはある。

「追加辞書」は読み込み時のコピーを使う。上にあるものを優先し、チェックを外すと検索対象から外れる。ファイルの更新を反映するには一覧から外して追加し直す。

「iCloud」の同期は2項目とも初期状態でオフ。使う場合は各 Mac で必要な項目をオンにして保存する。iCloud Drive の Suzuri フォルダに端末別の JSON が作られる。個人辞書は削除した語を含めて読みと表記ごとに新しい変更を採用し、入力設定は最後に保存したものを採用する。追加辞書、学習履歴、dotfiles は対象外。起動中は約1分ごとに確認する。オフにしても保存済みのファイルは残る。

## 設定

かな入力には `~/.config/suzuri/kana-rule.conf` が必要。config.toml と keybindings.toml は同じディレクトリに任意で配置できる。変更は未確定の入力が終わった後、次の入力開始時に読み込む。再ビルドや再起動は不要。

chezmoi で管理する場合、設定の管理元は `home/dot_config/suzuri/`。既存の AZIK ファイルを参照するには `symlink_kana-rule.conf.tmpl` に次の 1 行を置く。chezmoi のソースディレクトリが dotfiles リポジトリ内の home である構成を想定する。

```text
{{ joinPath .chezmoi.sourceDir ".." "macSKK" "kana-rule.conf" }}
```

手動で同じリンクを作る場合は、リポジトリのルートから次を一度だけ実行する。既に設定を配置している場合は不要。

```sh
mkdir -p ~/.config/suzuri
ln -s "$(cd ../dotfiles && pwd -P)/macSKK/kana-rule.conf" ~/.config/suzuri/kana-rule.conf
```

構文エラー時は直前の有効な設定を維持する。初回から読み込めない場合は学習を停止する。設定では TOML のうち、下記形式のテーブル、真偽値、エスケープなしの二重引用符付き文字列、行コメントに対応する。

**config.toml**

```toml
conversionKey = ":"
live = true
autoCommit = true
spacing = true
learning = true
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
"/" = "abbrev"
"ctrl-;" = "abbrev"
[composing]
"ctrl-h" = "backspace"
[selecting]
"ctrl-p" = "previous"
```

共通キーのほか idle / composing / selecting / abbrev / direct を指定できる。[既定値](Sources/SuzuriCore/Settings.swift)も参照。キーに "none" を割り当てると、その状態での既定の割り当てを解除できる。Ctrl+J は常に通過する。かな規則は同じ位置から最長一致で選び、同一キーの定義は最後のものを使う。

**保存先** は `~/Library/Application Support/Suzuri/history.sqlite`。学習を有効にすると確定した読みや表記、アプリ ID を記録する。学習をオフにしても既存の記録は消えない。旧版が保存した文章補完用の集計は参照せず、学習履歴のリセット時に削除する。差分は Zstd 圧縮、集計は平文で、暗号化はしない。個人辞書の指定は UTF-8 の SKK ファイルからの追加取り込み。参照元を変更しても以前の語は残る。学習だけを消す場合に限り `.build/release/suzuri reset-history` を使う。元の辞書は変更しない。
