# Mobile Discord RPC (YTLite private tweak)

YTLite の既存 Discord RPC クライアントが作る視聴情報を、PC を介さず iPhone 単体で Discord に表示する個人用 Tweak です。

- 対象: **SideStore で直接インストールする IPA**（LiveContainer は不可）
- 対象 YTLite: **6.0.3 の内部クラスに合わせています**
- 最低 iOS: **15.1**（Discord Social SDK の要件）
- 認証方式: 個人用 Discord Application + Public Client + OAuth2/PKCE
- バックエンド・サーバー・固定 IP・同じ Wi-Fi は不要

## 仕組み

```text
YTLite の既存 YTPDiscordRPC
  （プレイヤーイベント・動画/チャンネル/再生位置の取得はそのまま）
          │  POST /update JSON
          ▼
この Tweak の 127.0.0.1:3000 ループバック受信機
          │  MPCActivity へ変換
          ▼
Discord Social SDK（この IPA に同梱した公式 XCFramework）
          │  OAuth2 済みの Discord セッション
          ▼
Discord のプロフィール／ステータス
```

既存 YTLite のプレイヤーフックは増やしません。`YTPDiscordRPC -setServerURL:` を置き換えて送信先を
`http://127.0.0.1:3000/update` に固定し、受信した JSON を Discord Social SDK の Activity に変換します。
`rpcAddress` や YTLite 側の Discord 表示スイッチは、この専用ビルドで自動的に有効化されます。

ループバック受信機は **127.0.0.1 にだけ bind** し、`/update` と `/health` 以外を拒否します。
HTTP 応答にトークンや認証コードを含めません。

## 表示内容

PC 版 `YTPlus-Discord-RPC` の既定表示に合わせています。

| 項目 | 内容 |
|---|---|
| Activity type | Watching |
| Application name | YouTube Plus |
| Details | 動画タイトル（最大 128 文字） |
| State | チャンネル／作者名（2 文字以上、最大 128 文字） |
| Large image | 動画サムネイル URL。無い場合は `youtube_logo` アセット |
| Large image text | 動画タイトル |
| Small image | `play`／`pause` アセット |
| Timer | 再生中のみ開始・終了タイムスタンプ |
| Button | `Watch on YouTube`（`https://youtu.be/<video_id>`） |
| 停止 | Activity をクリア |
| 一時停止 | pause アイコンへ切替え、タイマーを外す。消去はしない |

## 必要なもの

1. iOS 15.1 以上の端末と SideStore
2. 復号済みの YouTube IPA（GitHub から直接ダウンロードできる URL）
3. **自分専用の Discord Application**
4. そのアプリでダウンロードした **Discord Social SDK の iOS／実機用アーカイブ**

> [!IMPORTANT]
> 既存 YTLite の Discord Application ID `1339738380581470380` は再利用しません。
> また、このリポジトリや Tweak に Discord の **Client Secret、Bot Token、ユーザートークン**を入れる必要はありません。

### 1. Discord Application を作る

[Discord Developer Portal](https://discord.com/developers/applications) で新しいアプリを作ります。

1. **Discord Social SDK → Getting Started** を開き、案内に従って Social SDK を有効化する
2. **OAuth2** で **Public Client** を有効にする（端末内で PKCE トークン交換を行うため）
3. Redirect URI に次を登録する

   ```text
   discord-<YOUR_APP_ID>:/authorize/callback
   ```

   `<YOUR_APP_ID>` は数字だけの Application ID に置き換える。`discord-` の接頭辞と `/authorize/callback` を一致させる。
4. **Discord Social SDK → Downloads** から iOS 用 SDK アーカイブをダウンロードし、GitHub Actions から直接取得できる URL を用意する（zip／tar.gz など、Media 側で自動展開できる形式）
5. **Rich Presence → Art Assets** に [`mpc/assets`](assets/) の3枚をアップロードする。Asset key は自動で小文字になる。
   - `youtube_logo.png` → `youtube_logo`
   - `play.png` → `play`
   - `pause.png` → `pause`

> [!NOTE]
> アセットをアップロードしないと、サムネイル URL が無い動画の大画像と、再生中／一時停止アイコンは表示されません。
> サムネイルがある通常の動画は、外部 HTTPS URL を `large_image` として使います。

### 2. IPA をビルドする

GitHub の fork（可能なら **private fork**）にこのリポジトリを置きます。Actions の
**Build private Mobile Discord RPC IPA** を開き、次の入力で実行します。

| 入力 | 内容 |
|---|---|
| `ipa_url` | 復号済み YouTube IPA の直接ダウンロード URL |
| `discord_app_id` | 自分専用 Discord Application の数字 ID |
| `discord_sdk_url` | 公式 Social SDK アーカイブの直接ダウンロード URL |
| `ytlite_version` | 既定は `6.0.3` |
| `ytlite_deb_url` | 任意。独自ビルドの YTLite deb を使う場合のみ指定 |
| `display_name` | インストール後の表示名（例: `YouTube`） |
| `bundle_id` | インストール先の Bundle ID（既定: `com.google.ios.youtube`） |

ワークフローは次を行います。

1. YTLite 6.0.3 の deb を取得
2. Discord Social SDK の **ios-arm64 実機スライス**を取得
3. `mpc/src` の Application ID プレースホルダをビルド時だけ置換
4. Theos で `YTLiteMobileRPC.dylib` をビルド
5. `cyan` で既存の YTLite deb と Mobile RPC deb を IPA に注入
6. アプリの Info.plist に `discord-<APP_ID>` URL スキームと `discord` クエリを追加
7. `discord_partner_sdk.framework` を `YouTube.app/Frameworks/` に埋め込み
8. 未署名の IPA を **Artifact** と **Release** に出力

出力例:

```text
YouTubePlus_MobileRPC.ipa
```

### 3. SideStore でインストール

1. SideStore の **+** から生成された IPA を選ぶ
2. `bundle_id` を既定の `com.google.ios.youtube` にした場合、普通の YouTube と競合するので必要に応じて既存の YouTube を先に退避／削除する
3. インストール後に YouTube を起動する
4. 初回起動時は `Mobile Discord RPC` 設定画面が自動で開く。開かない場合は次を開く

   ```text
   YouTube → 設定 → YouTube Plus → Discord RPC → Mobile Discord RPC
   ```

5. **Discord と連携** をタップし、Discord の認可画面で許可する
6. **YouTube Plus の視聴状態を Discord に表示** を ON にする
7. 一度 YouTube を完全に終了して再起動し、動画を再生する

> [!WARNING]
> **LiveContainer では使用しないでください。** ゲストアプリのカスタム URL スキームが iOS に登録されないため、
> OAuth のコールバックがアプリへ戻れません。**SideStore で直接インストールした IPA でのみ認証できます。**
> SideStore 版と LiveContainer 版は Keychain も共有しません。

## 認証・セキュリティ

- Discord Social SDK の `Authorize` で `openid sdk.social_layer_presence` を要求します。
- 戻ってきた認可コードは端末内で PKCE `GetToken` に渡します。Client Secret は不要です。
- アクセストークンとリフレッシュトークンはこのアプリの Keychain に保存します。
  `AfterFirstUnlockThisDeviceOnly` を使用し、UserDefaults・ログ・HTTP 応答には出しません。
- 期限切れ前に SDK のコールバックでリフレッシュします。失敗した場合はトークンを消して設定画面に状態を出し、
  勝手に認可画面をループしません。
- 通信は Discord SDK から Discord への通常の HTTPS 通信だけです。PC への LAN 通信は行いません。
- 古い PC 用アドレスは `setServerURL:` をフックして無視し、必ずループバックに固定します。

## 開発・検証

### ホストでできる検証

```bash
# Python: 設定置換と IPA 整形のテスト
python3 -m unittest discover -s mpc/tests -p 'test_*.py' -v

# Foundation のみを使うコアテスト
# macOS: Xcode Command Line Tools で実行
# Ubuntu: sudo apt install clang gnustep-devel gobjc libblocksruntime-dev 後に実行
bash mpc/tests/run_core_tests.sh
```

`mpc/src` を直接置換したくない場合は、テスト用にコピーして `configure-discord.py` を実行してください。
CI では Ubuntu 上の `.github/workflows/mpc-tests.yml` がコアテストを実行します。

実装時に確認したこと:

- 設定置換・IPA 整形スクリプトの Python テストが成功
- GNUstep Foundation 上で Objective-C のコアテスト（JSON 状態、タイムスタンプ、フォールバック、URL 検証など）が成功
- 実物の Discord Social SDK ヘッダー／iOS 実機バイナリに対して Theos で Tweak のコンパイルとリンクが成功
- IPA への SDK 同梱・URL スキーム追加はテスト用 IPA で機械的に検証済み

実機の YouTube 上での Discord 認可・プロフィール表示は未確認です。最初のビルド後に設定画面で動作を確認してください。

### Tweak を単体でビルド

Theos と公式 Discord Social SDK の配置後:

```bash
cd mpc
export THEOS=/path/to/theos
mkdir -p "$THEOS/vendor/discord"
cp -R /path/to/discord_partner_sdk.framework "$THEOS/vendor/discord/"
python3 scripts/configure-discord.py --app-id <APP_ID>
make clean package DEBUG=0 FINALPACKAGE=1 DISCORD_SDK_DIR="$THEOS/vendor/discord"
```

## 既知の制約

- YTLite 6.0.3 の内部実装（`YTPDiscordRPC`、`YTPSettingsBuilder`、`DVNTableViewController`）を利用しています。
  YTLite を更新すると、どちらのクラス／メソッドも変わっていないか確認が必要です。
- 設定画面の行追加 hook が利用できない版では、起動時の初回設定画面以外から設定を開けない可能性があります。
- 既存 YTLite の Discord RPC 表示は、この専用 IPA では常時有効にしています。表示自体の ON/OFF は
  `Mobile Discord RPC` のスイッチで行います。
- 実機での Discord アカウント認可・Rich Presence 表示確認は、各自の Discord Application ID と SDK を使って行ってください。
  このリポジトリには Client Secret、SDK バイナリ、IPA、個人のトークンは含まれません。
- アプリが完全に終了・サスペンドされた後の自動復帰は iOS のバックグラウンド制約を受けます。YouTube の再生を続けている間は更新対象です。
- アプリアイコンや既存 YTLite の機能は変更しません。YTLite 側の deb はそのまま注入しています。
