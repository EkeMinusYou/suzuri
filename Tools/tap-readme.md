# Suzuri Homebrew tap

Apple Silicon、macOS 26 以降。次のコマンドでインストールできます。

```sh
brew install --cask EkeMinusYou/suzuri/suzuri
```

v0.1.1 から Developer ID で署名し、Apple の公証チケットを添付しています。v0.1.0 をお使いの場合は更新してください。

更新は次のコマンドで行います。

```sh
brew update
brew upgrade --cask EkeMinusYou/suzuri/suzuri
```

既存の手動インストール版がある場合は、入力ソースを切り替え、既存アプリを退避してからインストールしてください。
かな入力には `~/.config/suzuri/kana-rule.conf` が必要です。[初期設定の手順](https://github.com/EkeMinusYou/suzuri#インストール) と [ローマ字入力の設定例](https://github.com/EkeMinusYou/suzuri/blob/main/examples/kana-rule.conf) を参照してください。
[設定と使い方](https://github.com/EkeMinusYou/suzuri#設定)
