# Suzuri Homebrew tap

Apple Silicon、macOS 26 以降。次のコマンドでインストールできます。

```sh
brew install --cask EkeMinusYou/suzuri/suzuri
```

初回起動には macOS のセキュリティ検査が適用されます。v0.1.0 はアドホック署名で Apple の公証を受けていないため、起動が拒否される場合があります。

更新は次のコマンドで行います。

```sh
brew update
brew upgrade --cask EkeMinusYou/suzuri/suzuri
```

既存の手動インストール版がある場合は、入力ソースを切り替え、既存アプリを退避してからインストールしてください。
かな入力には `~/.config/suzuri/kana-rule.conf` が必要です。[初期設定の手順](https://github.com/EkeMinusYou/suzuri#インストール) と [ローマ字入力の設定例](https://github.com/EkeMinusYou/suzuri/blob/main/examples/kana-rule.conf) を参照してください。
[設定と使い方](https://github.com/EkeMinusYou/suzuri#設定)
