# Suzuri Homebrew tap

Apple Silicon、macOS 26 以降。初回登録にはこの Tap の SSH 読み取り権限が必要です。

```sh
brew tap EkeMinusYou/suzuri git@github.com:EkeMinusYou/homebrew-suzuri.git
brew install --cask EkeMinusYou/suzuri/suzuri
```

更新は次のコマンドで行います。

```sh
brew update
brew upgrade --cask EkeMinusYou/suzuri/suzuri
```

既存の手動インストール版がある場合は、入力ソースを切り替え、既存アプリを退避してからインストールしてください。
かな入力には `~/.config/suzuri/kana-rule.conf` が必要です。
[設定と使い方](https://github.com/EkeMinusYou/suzuri#設定)
