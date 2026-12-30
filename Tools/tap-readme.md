# Suzuri Homebrew tap

Apple Silicon、macOS 26 以降。非公開のソースリポジトリとこの Tap の両方にアクセスできるアカウントで GitHub CLI と SSH を設定してください。

```sh
brew tap EkeMinusYou/suzuri git@github.com:EkeMinusYou/homebrew-suzuri.git
HOMEBREW_GITHUB_API_TOKEN="$(gh auth token)" brew install --cask EkeMinusYou/suzuri/suzuri
```

更新は次のコマンドで行います。

```sh
brew update
HOMEBREW_GITHUB_API_TOKEN="$(gh auth token)" brew upgrade --cask EkeMinusYou/suzuri/suzuri
```

トークンはコマンドの実行時だけ渡します。設定ファイルには書き込まないでください。
既存の手動インストール版がある場合は、入力ソースを切り替え、既存アプリを退避してからインストールしてください。
かな入力には `~/.config/suzuri/kana-rule.conf` が必要です。
[設定と使い方](https://github.com/EkeMinusYou/suzuri#設定)
