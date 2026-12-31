# YTKACE + VolumeBoostYT + Mobile Discord RPC (main)

`main` は、実機で動作確認済みの以下の3要素構成をビルドするブランチです。

- **YTKACE**（[`itzzace/ytkace`](https://github.com/itzzace/ytkace)、MIT・ライセンス認証なし）
  - 広告ブロック・動画/音声/Shorts/プレイリストのダウンロード・SponsorBlock などを提供
  - プレイヤープールを書き換えないため Shorts の次送りがスムーズ
- **修正版 VolumeBoostYT v1.1.0**（右端ジェスチャーでスクロールを奪わないパッチ済み）
- **単独動作版 Mobile Discord RPC**（YTPlus 不要。画面内の小さな「RPC」ボタンから設定を開く）

## GitHub Actions でのビルド

> **注意**：`cherjp/YTLite` リポジトリでは GitHub 側で Actions の新規実行がブロック（API 上は enabled だが dispatch/push ジョブが起動せず永遠にキュー待ち）される事象が発生しました。そのため現行の CI ビルドは同じコードを push した独立リポジトリ **`cherjp/ytkace-combo-ci`** 上で実行し、公開リリースもそちらに出力しています。

ワークフロー **`Build YTKACE + VolumeBoostYT + Mobile RPC IPA`**（`.github/workflows/ytkace-ipa.yml`）を `workflow_dispatch` で実行します（`main` ブランチ）。

1. Mobile Discord RPC と VolumeBoostYT をソースからビルドします。
2. 公式 YTKACE IPA の実行ファイルに、上記2つの `LC_LOAD_DYLIB` だけを追記します（`__text` は公式 IPA とバイト単位で一致検証済み）。
3. `CydiaSubstrate.framework`（VolumeBoostYT の実行時依存）と `discord_partner_sdk.framework` を同梱し、すべての `@rpath` 依存が解決できることを自動検査します。
4. 公開リリースに `YTKACE_VolumeBoost_MobileRPC.ipa` をアップロードします（SideStore 等で再署名してインストール）。

## 過去の YTPlus / MaxTube 系の試行について

- これまでの YTPlus / ローダー方式のビルド・試行履歴は、ブランチ **`backup/ytplus-main-before-ytkace`** にそのまま保存されています。
- 確定済みの参照用リリースとして **`ytkace-combo-2`**（動作確認済み IPA）も残しています。
