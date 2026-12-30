# 開発とリリース

## インストールしないテスト

Swift 6.1 以降と pkg-config、libzstd の開発ファイルが必要。Homebrew では pkgconf と zstd に相当する。通常テストは合成打鍵と一時 DB を使う。モデル、通信、個人辞書、入力ソースの登録、実キー送信は不要。

```sh
nice -n 10 swift test -j 2
swift build -j 2 --product suzuri
.build/debug/suzuri examples/kana-rule.conf ':kyou' '<space>' '<enter>'
```

CLI の各引数は一まとまりの入力。山括弧は [Action](../Sources/SuzuriCore/Editor.swift) の操作名。標準出力に元の打鍵も出るため、評価には架空の文だけを使う。

未確定文字列の[編集仕様、回帰テスト、ランダム操作の再実行](editing.md)を参照。編集テストは `swift test -c release -j 2 --filter Editing` で実行できる。推論を含まない[編集操作の測定](quality.md)には `Tools/quality.sh --editing` を使う。

## 実モデルと Suzuri.app

以下はリポジトリのルートから実行する。最初のスクリプトだけがネットワークを使う。Swift 製の `suzuri-dict`で辞書を索引化する。重みと辞書は .build 以下に置き、Git に追加しない。

```sh
Tools/prepare-assets.sh
unset SUZURI_RULES
export SUZURI_MODEL="$PWD/.build/model.gguf"
export SUZURI_TERMS="$PWD/.build/terms.sqlite"
export VECLIB_MAXIMUM_THREADS=1
nice -n 10 swift test -c release -j 2
nice -n 10 .build/release/suzuri examples/kana-rule.conf ':/GitHub' '<enter>' 'de/push' '<enter>' suru '<space>'
Tools/build-app.sh
Tools/check-app.sh
```

`SUZURI_RULES` を使うテストと evaluate は [評価用 AZIK](spec.md#カスタム-azik-とキー割り当て) が前提。手元に同じ規則がない場合は `unset SUZURI_RULES` の状態で swift test とビルドを実行し、evaluate は省略する。公開用のローマ字設定は通常テストで別に検証する。

資材を用意して SUZURI_RULES を設定した後は `Tools/verify-release.sh` で Release テスト、実モデル評価、アプリ作成と検査を一括実行できる。通常入力の 2 件が一致しない場合、変換の第一候補が仕様例 13 件、追加例 18 件を下回る場合、候補内に正解がない場合、長文の最終表示が変わった場合はアプリ作成前に停止する。処理時間は記録のみ。インストールや入力ソースの操作は行わない。

ビルド結果は `.build/Suzuri.app`。アプリには個人設定を含めない。モデル未指定時は辞書と読みだけで動作する。ビルド時に libzstd とライセンスを同梱し、アドホック署名とオフライン検査が成功してからビルド結果を置き換える。配布版の対応環境は Apple Silicon、macOS 26 以降。

- 重みは Miwa-Keita の [zenz-v3.5-xsmall-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf)（CC BY-SA 4.0、無変更）。参照用 llama.cpp は組み込まない。
- [SKK-JISYO.L](https://github.com/skk-dev/dict/blob/0a164e6b990c5eb5b59eb7d8789f08865dc2f644/SKK-JISYO.L)（SKK Development Team ほか、GPL-2.0-or-later）の読みと表記を検索用 SQLite に変換する。元ファイル、ライセンスと索引生成用の Swift ソースを Suzuri.app に同梱する。送り仮名の対応は限定的。

### 変換品質と候補表示までの時間

モデルと辞書を用意し、同じ Mac で次のコマンドを実行する。個人辞書と学習履歴を使わずに `Tools/quality.tsv` の直前文脈、読み、期待表記を比較する。

```sh
Tools/quality.sh --staged
Tools/quality.sh --interactive
SUZURI_PAUSE_MS=100 Tools/quality.sh --interactive
Tools/quality.sh --interactive --cold
```

`--staged` は先行推論と再評価をそれぞれ完了まで測る。`--interactive` は IME と同じ候補要求処理を使い、読みを渡してから指定時間（既定0 ms）後に Space を押したときの初回一覧を測る。通常はモデル準備を先に済ませ、その時間を別に表示する。`--cold` は初回の候補要求に準備時間を含める。ウィンドウ描画やアプリ間通信は含まない。

正解数は全例について先頭、上位3件、上位9件、一覧全体で示す。時間の中央値と95パーセンタイルは先頭例を除く。Zenz、キャッシュ、暫定表示は利用した例数、scored は再評価に使えた候補数の合計。暫定表示後の追加候補は初回の正解率に含めない。

## 配布

[Release](../.github/workflows/release.yml) は `v0.1.0` 形式のタグの push で起動する。検証済み ZIP と SHA-256 を GitHub Releases に配置し、実際のアセットを Homebrew でテストしてから Tap を更新する。Tap への書き込みには専用の Deploy Key を Actions Secret `TAP_DEPLOY_KEY` として使用する。手動実行は既定で検証のみ。`tap_only` を選ぶと main から最新リリースの Cask 更新だけを再実行できる。

### Developer ID 署名と Apple 公証

タグを push する前に、Suzuri リポジトリの Actions Secrets に以下を設定する。値をソースコードや Actions のログに出力しない。

| Secret | 用途 |
| --- | --- |
| `MACOS_SIGN_P12` | Developer ID Application 証明書と秘密鍵を格納した、パスワード付き PKCS#12 ファイルの Base64 |
| `MACOS_SIGN_PASSWORD` | PKCS#12 のパスワード |
| `APPLE_ID` | 公証を申請する Apple Account |
| `APPLE_APP_SPECIFIC_PASSWORD` | 公証用のアプリ用パスワード |

[署名処理](../Tools/sign-app.sh) は libzstd、辞書ツール、設定アプリ、IME の順に Hardened Runtime とタイムスタンプを指定して署名する。[公証処理](../Tools/notarize.sh) は GitHub ホストの一時キーチェーンに証明書を読み込み、証明書から Team ID を取得する。Apple の応答が `Accepted` であることを確認してチケットをアプリに添付し、改めて配布用 ZIP を作成する。展開後のチケット、Gatekeeper、パッケージの検査が成功した ZIP のみを GitHub Releases にアップロードする。

手動の検証ビルドはアドホック署名のまま終了し、署名用の Secrets にアクセスしない。既存の v0.1.0 はアドホック署名で配布されたため、新しい手順での公開には新しいバージョンタグを使う。

## 開発用 Mac ですぐ試す

初回は `Tools/prepare-assets.sh` でモデルと辞書を用意する。変更後は対象のテストを実行してからリポジトリのルートで次を実行する。

```sh
Tools/dev-install.sh
```

GitHub のリリースや Homebrew を経由せず、ローカルでビルドと検査を行う。初回は `~/Library/Input Methods/Suzuri.app` に配置する。既存の開発版があれば検査済みのアプリと一括で入れ替え、旧版は表示された `.build/rollback.*/Suzuri.app` に残す。配布版やシンボリックリンクは上書きしない。

Suzuri が選択中なら、別の入力ソースに切り替わるまで最大60秒待つ。切り替わったら旧プロセスの通常終了を依頼し、終了後に新版をバックグラウンドで起動する。選択中のまま時間が過ぎた場合は起動中のプロセスを維持し、次回起動時から新版になる。入力ソースの選択と設定ファイルは変更しない。
