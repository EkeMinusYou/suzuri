# Suzuri

Suzuri は、SKK のように**かな漢字変換を始める位置を自分で指定する** macOS 向けの日本語入力メソッドです。

ふだんは打ったかながそのまま確定します。変換したいところで `:` を1回押すと、そこから先を端末内の辞書と小型言語モデルでライブ変換します。

SKK の Sticky Shift にあたるキーは、標準設定では `:` です。読みの途中でもう一度押すと、送り仮名の始まりを指定できます。`/` で始める Abbrev（英字の見出しによる変換）や、[SKK 形式の個人辞書の読み込み・書き出し](docs/usage.md)にも対応しています。

[最新版](https://github.com/EkeMinusYou/suzuri/releases/latest) · [入力と辞書の使い方](docs/usage.md) · [打鍵統計と配列の提案](docs/usage.md#配列と提案) · [設定](#設定) · [開発ガイド](docs/development.md)

## インストール

**Apple Silicon 搭載 Mac、macOS 26 以降、Homebrew** が必要です。v0.1.1 から、配布版には Developer ID 署名と Apple の公証チケットが付いています。旧版の v0.1.0 をお使いの場合は更新してください。動作を確認するまで、普段の入力ソースを残してください。

### 1. Homebrew でアプリを入れる

手動でインストール済みの場合は、別の入力ソースに切り替え、既存の `~/Library/Input Methods/Suzuri.app` を退避してから実行してください。

```sh
brew install --cask EkeMinusYou/suzuri/suzuri
```

### 2. かな入力の規則を用意する

`~/.config/suzuri/kana-rule.conf` が必要です。すでに設定している場合はこの手順をスキップしてください。初めて使う場合は、以下で[ローマ字入力の設定例](examples/kana-rule.conf)を保存できます。既存のファイルやシンボリックリンクは上書きしません。

```sh
(
  set -eu
  dir="$HOME/.config/suzuri"
  mkdir -p "$dir"
  if [ ! -e "$dir/kana-rule.conf" ] && [ ! -L "$dir/kana-rule.conf" ]; then
    tmp=$(mktemp "$dir/romaji.XXXXXXXX")
    trap 'unlink "$tmp"' EXIT
    curl -fsSL https://raw.githubusercontent.com/EkeMinusYou/suzuri/main/examples/kana-rule.conf -o "$tmp"
    ln "$tmp" "$dir/kana-rule.conf"
  fi
)
```

AZIK などの独自配列を使う場合は、手元の規則ファイルを同じ場所に置くか、シンボリックリンクで参照できます。

### 3. 入力ソースに追加する

「システム設定」→「キーボード」→「テキスト入力」の「編集」を開き、左下の「＋」から Suzuri を追加します。一覧に出ない場合は、作業を保存してログアウトし、ログインし直してください。入力メニューから Suzuri を選び、テキストエディットなどで試してください。

## 最初の入力

以下は上記のローマ字設定例での操作です。変換候補と順序は辞書や学習履歴によって変わります。

| 入力 | 動作 |
| --- | --- |
| `yoroshikune` | 「よろしくね」と順に確定します |
| `:kyou` → Space | 「きょう」の候補を開きます。「今日」を選んで Enter で確定します |
| `:ka:ku` | 2回目の `:` で送り仮名を区切り、「書く」などの候補を開きます |
| `:kyou@` | 読み全体を「キョウ」で確定します |
| `/GitHub` → Enter | 大文字・小文字を保って「GitHub」を確定します |
| `/apple` → Space | 英字の見出しで辞書を引きます（Abbrev） |
| `::` / `z/` | 「:」 / 「・」を入力します |

**Enter の動作**　▽ は入力中、▼ は候補の選択中です。どちらも Enter で確定します。通常のかなは完成した時点で確定するため、未確定文字がなければ Enter はアプリの改行や送信になります。

- 候補は Space で次へ、小文字の `x` で前へ移動します。Esc で読みに戻れます。
- 読みを補完するには Tab、逆順にたどるには Shift+Tab を押します。
- 英数とひらがなは英数・かなキー、または Shift+F10・Shift+F8 で切り替えます。
- [単語登録、再変換、日英の空白、辞書の更新](docs/usage.md) も利用できます。

## 設定

入力メニューの「Suzuri 設定…」からライブ変換、英単語の前後の空白、学習、辞書、iCloud 同期を設定できます。「入力」の変更は「設定を保存」で `~/.config/suzuri/config.toml` に書き込まれます。ファイルを直接編集した場合も、設定画面と次の入力に反映されます。「辞書」では個人辞書の検索・追加・編集・削除ができます。

| ファイル | 用途 |
| --- | --- |
| `~/.config/suzuri/kana-rule.conf` | 必須。打鍵とかなの対応。例は `ka,か` |
| `~/.config/suzuri/config.toml` | 任意。変換開始キー、ライブ変換、学習など |
| `~/.config/suzuri/keybindings.toml` | 任意。状態別のキー割り当て |

設定は次の入力開始時に読み直します。再ビルドや再起動は不要です。[設定例と優先順位](docs/usage.md#ファイル設定) を参照してください。

## データの保存と通信

- 変換と推論はオフラインで動作します。文脈には Suzuri で直前に確定した文字を使います。再変換は明示的に選択した範囲を読み取ります。
- 学習は既定でオンです。確定した読み・表記やアプリ ID などを個人辞書とともに `~/Library/Application Support/Suzuri/history.sqlite` に保存します。データベースは暗号化していません。学習をオフにしても過去の履歴と登録語は残ります。
- 辞書の自動更新と iCloud Drive 同期は既定でオフです。「辞書」タブで使用する辞書と自動更新の頻度を個別に選べます。標準辞書の更新は GitHub に、URL から追加した辞書の更新は指定した配布先に接続します。同期を有効にすると、選択した個人辞書や入力設定を iCloud Drive に保存します。[同期の対象](docs/usage.md#辞書の操作と設定画面)

## 更新と削除

```sh
brew update
brew upgrade --cask EkeMinusYou/suzuri/suzuri
```

削除するときは、別の入力ソースに切り替え、システム設定から Suzuri を外してから `brew uninstall --cask EkeMinusYou/suzuri/suzuri` を実行します。辞書の自動更新を有効にしている場合は、削除前に各辞書の [自動更新を解除](docs/usage.md#標準辞書の更新) してください。設定・個人辞書・学習履歴は残ります。

## 開発とライセンス

[ビルドとテスト](docs/development.md) · [入力仕様](docs/spec.md) · [技術設計](docs/architecture.md) · [推論照合](docs/inference.md) · [実機テスト](docs/device.md)

Suzuri 本体とサンプル設定は [MIT License](LICENSE) です。モデル、辞書、Zstandard の利用条件は [第三者著作物の一覧](THIRD_PARTY_NOTICES.md) を参照してください。
