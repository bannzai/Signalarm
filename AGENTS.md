# Alarmify

外部サービスからの HTTP リクエスト (Webhook / REST API) を契機に、ユーザーが操作していない iPhone の AlarmKit アラームを登録・更新する iOS アプリ。

## 概要
@documents/PROJECT.md

## Xcode プロジェクト構成の変更

- `Alarmify.xcodeproj` をプロジェクト構成の唯一の正とする。XcodeGen と `project.yml` は使わず、`xcodegen generate` を実行しない (理由: [ADR 0002](documents/adr/0002-manage-xcode-project-directly.md)。機械検査: `~/.agents/skills/create-new-app/scripts/check-setup.sh` の `xcode-project-source` 項目)
- ターゲット、ファイル、Build Settings、Build Phases、Scheme、Swift Package の変更は Xcode の GUI で行う。自動化が必要な場合は、プロジェクト構成を `Alarmify.xcodeproj/project.pbxproj`、Scheme を `Alarmify.xcodeproj/xcshareddata/xcschemes/*.xcscheme` で直接編集する
- 変更後は `git diff -- Alarmify.xcodeproj` で意図した差分だけであることを確認し、下記のビルドとテストで確認する
- app と Extension で共有するファイルは `Alarmify/Shared/` に置き、両ターゲットに所属させる。`AlarmMetadata` 準拠型の所属要件は `.claude/rules/ios-alarmkit-constraints.md` に従う

## 検証方法

ビルド・テスト・Simulator をどのマシンで動かすかは、このリポジトリでは決めず、ユーザー設定 (`~/.claude/CLAUDE.md` と、verify skill `~/.claude/skills/verify/SKILL.md` の「実行場所の判定」、ios-simulator skill `~/.claude/skills/ios-simulator/SKILL.md` の Phase 1) に従う。下は、このリポジトリに固有の入口と、特定の環境でしか確かめられない項目だけを書く。

- シミュレータビルドとユニットテストを CI で流す時: `.github/workflows/ci.yml` の `build-and-test` (macOS runner でアプリとスクリーンショット用ターゲットのビルド、`xcodebuild test` を行う) を使う。`build-and-test` は PR の push では動かず (PR で動くのは Functions の `functions` だけ)、`gh workflow run ci.yml --ref <ブランチ>` の手動起動で流す (マージの前は `auto-merge-pr.sh` が PR の head で起動して成功を確かめる)。結果は `gh pr checks` か `gh run list --workflow ci.yml --branch <ブランチ> --event workflow_dispatch` で見て、失敗したら `gh run view <run ID> --log-failed` のログで原因を調べる
- 引数なしの `make` は `ios` target を実行する (simulator 向けにビルドし、sim-boot で起動したプロジェクト固有 simulator へ install + launch する。人が手で動作確認するための入口で、検査・テストは含まない)。検査・テストを一括で行うのは `make verify`。CI (`.github/workflows/ci.yml`) と同じ検査をまとめたもので、`build-ios`・`test`・`test-functions` の後に Functions の lint と、スクリーンショット基盤 (`AppStoreScreenshotsUITests` / `AlarmifySnapshotUITests`) の `build-for-testing` を実行する。LicenseList のビルドプラグインの承認 (`~/Library/org.swift.swiftpm/security/plugins.json`) が無い環境では xcodebuild が Validate plug-in で止まる (exit 65。出典: `.github/workflows/ci-e2e.yml` の「ライセンス生成プラグインを準備」step のコメント) ため、初回は CI と同じく `bash scripts/prepare_license_list_plugin.sh` を先に実行する
- 動作確認 (UI・挙動): `/ios-simulator` skill を起点にする
  - simtunnel (GitHub Actions macOS Runner 上のリモート iOS Simulator) を使う時: 検証対象のブランチを push してから `SIMTUNNEL_REPO=bannzai/Signalarm ~/ghq/github.com/bannzai/simtunnel/local/simtunnel up <セッション名> --ref <ブランチ> --wait` で起動する (`--ref` を省略すると main がビルドされる)。caller workflow は `.github/workflows/simulator-session.yml`、セッション名は worktree 名 (`issue-N` 等)。操作・スクリーンショットは `/ios-simulator` skill の `scripts/ios-wda.sh --session <セッション名>` (セッション途中から使う場合) か、`.mcp.json` に書き込んだ mobile-mcp 互換ツールで行う。確認が終わったら `simtunnel down <セッション名>` で閉じる (macOS runner の並列上限を CI と共有するため放置しない)
  - 到達困難な状態 (push 到着・課金状態等) は開発者メニューで作る (`.claude/rules/debug-menu-for-verification.md`)。リモートでは `xcrun simctl` や起動引数を使えないため、必要な操作が無ければ開発者メニューに追加してから検証する
  - simtunnel では成立しない手順: Maestro E2E・XCUITest・StoreKit 検証・`xcrun simctl` を伴う手順 (`documents/push-payloads/` の `simctl push` を含む) は mobile-mcp 互換ツールの操作だけでは行えないため、ios-simulator skill の `decide-route.sh` に `--reason maestro` / `xcuitest` / `storekit` / `simctl` で申告して経路を決める。`decide-route.sh` が `ROUTE=local` を出した時は `/sim-manager` (sim-boot) で起動し、アプリは `make ios` で起動する
- push 経路の確認: APNs を使わずに `xcrun simctl push <UDID> com.bannzai.Alarmify documents/push-payloads/<ファイル>.apns` で simulator へ payload を投げられる。`schedule.apns` (visible push。`mutable-content: 1`) と `background.apns` (background push。`content-available: 1`) を用意している。payload の形式は `Alarmify/Shared/AlarmRequest.swift` が正。simulator で確認できるのは payload の形式と通知の表示までで、受信処理 (Notification Service Extension / `didReceiveRemoteNotification`) は走らない (下記「push → AlarmKit 登録の経路」)
- App Check: アプリ向け API (`appApi` / `deleteAccount`) は `X-Firebase-AppCheck` の App Check トークンを検証する。適用段階 (監視のみ / 強制) は `firebase/functions/.env.alarmify-prod` の `ALARMIFY_APP_CHECK_ENFORCEMENT` で切り替え、simulator ではデバッグトークンを環境変数 `FIRAAppCheckDebugToken` で渡す (simtunnel は `ios-wda.sh launch --env-file`、ローカルは `SIMCTL_CHILD_` 接頭辞)。登録・受け渡し・切り替えの手順と現在の段階は `documents/app-check.md`
- バックエンド (アプリ向け API) の確認: Firebase Auth の匿名認証は `CODE_SIGNING_ALLOWED=NO` のビルドだと keychain へアクセスできず失敗する。simtunnel の runner がアプリのビルドに使う `make build-ios` (`.github/workflows/simulator-session.yml`) は `Makefile` の `SIM_CODE_SIGN` で simulator 向けを ad-hoc 署名する (証明書不要) ため、その成果物では匿名認証が動く。バックエンドを起動せずに API トークン画面やアカウント削除の画面フローを確認する時は、アプリの開発者メニュー (DEBUG / TestFlight のみ) で「通信をスタブに差し替える」を有効にする (スタブの削除は Firebase Auth の実アカウントを変えない)
- AlarmKit の発火確認は「1〜2 分後のアラーム」で行う。発火判定は画面表示で行う (simulator は sound `.default` だと鳴らない癖がある)。発火 UI は Live Activity として描画されるため、simslim を適用した simulator では `widgets` カテゴリのデーモンを残す (`simslim on <UDID> --except store,widgets`。既定の slim では `ActivityKit.ActivityError.connnection` で発火 UI が出ない)
- push → AlarmKit 登録の経路は simulator では検証できない。`xcrun simctl push` は SpringBoard がローカル通知として扱うため、visible push は Notification Service Extension を経由せずに表示され、`content-available` だけの payload は破棄されて `didReceiveRemoteNotification` も呼ばれない。この経路の確認は実機 + 実 APNs (#14 の実機 QA) で行い、`AlarmRequest` → `AlarmKitScheduler.apply` の app 側の処理は開発者メニューの「push payload を適用」で確認する
- 課金商品の登録: App Store Connect のサブスクリプションは `fastlane/in_app_purchases/appstore.config.json`、RevenueCat の products / entitlement / offering は `fastlane/in_app_purchases/revenuecat.config.json` が正で、それぞれ `/appstore-in-app-purchase` (`iap_apply_subscriptions.sh --config <ファイル>`) と `/revenuecat-product-setup` (`rc_apply_config.sh <ファイル>`) で冪等に適用する (適用コマンドは各ファイルの `comment`)。商品 ID・価格は `Alarmify.storekit` と一致させる
- 課金の確認: 商品定義は `Alarmify.storekit` が正で、`AlarmifyTests/StoreKitConfigurationTests.swift` が `SKTestSession` (テストバンドルから読み込む) で商品解決・購入まで検証する (iOS 26.5 の simulator runtime では StoreKit Testing が機能しないため skip する)。Run の scheme は `Alarmify.storekit` を参照しない。`Config.local.xcconfig` に `appl_` キーを置いた時に RevenueCat が検証できないローカル生成のトランザクションにならないようにするためで、実ストア (sandbox) の購入導線はそのまま動く。RevenueCat の購入導線は API キーがある環境でのみ動き、無い環境ではペイウォールが価格を出さずに再読み込み導線を表示する (構成: [ADR 0004](documents/adr/0004-revenuecat-entitlement-and-api-key.md))
- バックエンド (`firebase/functions/`) のテスト: `make test-functions`。型検査の後、Firestore / Auth エミュレータ (`demo-alarmify`) 上で vitest を実行する (`npm --prefix firebase/functions test` と同じ。エミュレータの実行に JDK が必要)。lint は `npm --prefix firebase/functions run lint`。エミュレータのポートは `firebase/firebase.json` を正とし、アプリの接続先 (`Alarmify/API/AlarmifyBackend.swift`) もそれに揃える
- エミュレータだけを起動して API を手で叩く場合は `make emulators` (Firestore / Auth)。実プロジェクトへ接続するテストは書かない
- 実機確認: `make install-device` (接続中の実機へ install + launch)。APNs のデバイストークン取得・実 push の受信・App terminated / Device locked 状態の挙動は実機でしか検証できない

## 配布とデプロイ

- iOS の TestFlight 配布は `.github/workflows/ios-deploy.yml` (main へのマージで自動起動。手動起動は workflow_dispatch)。署名アセットの発行・Secrets の登録・初回配布までの手順は `documents/ios-testflight-distribution.md`
- 紹介サイト (`pages-deploy.yml`) と API の中継の Worker (`api-proxy-deploy.yml`) は、`origin/main` のコミットに公開用の tag (日時は `date '+%Y%m.%d.%H%M%S'`。紹介サイトは末尾 `.web`、Worker は末尾 `.server`。例: `202612.21.163000.web`) を付けて `refs/tags/<tag>` を push した時だけ本番に配信する。前の版に戻す時は `gh workflow run <workflow> --ref <前の tag>`。tag 以外の ref の手動の起動は配信の job を飛ばし、tag のコミットが `origin/main` に含まれない実行と、tag の push で起動したのに同じ末尾のより新しい tag がある実行は、`scripts/release/check-release-ref.sh` が配信の前に失敗させる
- Functions のデプロイはローカルが `make deploy-functions`、CI が `.github/workflows/functions-deploy.yml` (workflow_dispatch)。デプロイ先は `firebase/.firebaserc` の alias で明示する。手順は `documents/functions-deploy.md`

## ストア素材

- App Store スクリーンショット: `AppStoreScreenshots/Sources/` のスクショページ (背景 + キャッチコピー + デバイスフレーム + モック画面) を `./scripts/generate_screenshots/generate_appstore_screenshots.sh` で撮影し、`./scripts/generate_screenshots/apply_variant.sh signal` で `fastlane/screenshots/{ja,en-US}/` へ配置してコミットする (手順・バリアント・撮影デバイスは `scripts/generate_screenshots/README.md`)。配色は `AppStoreScreenshots/Sources/DesignTokens.swift` が正で、LP (`docs/index.html`) とアプリアイコンに揃える。UITest はローカル simulator でしか実行できない
- 本番画面の翻訳品質チェックは `.claude/skills/detect-mistranslation/SKILL.md`、撮影対象の追加は `scripts/snapshot_ui_tests/README.md` に従う
- ヘッダークリエイティブ (App Store の product page header / search results) と LP の OGP 画像: `bash scripts/generate_header_creative/generate_header_creative.sh` が `fastlane/creative_assets/` と `docs/og.png` を再生成する (冪等)。入稿前の検証は `/appstore-header-creative` skill の `check_header_asset.sh`
- アプリアイコン: `Alarmify/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (1024×1024、alpha なし)。差し替え時は `/ios-app-icon-generator` skill を使い、`docs/icon.png` (512×512) も同じ画像から作り直す

## 公開サイトとバックエンド

- `docs/` は Cloudflare Pages (プロジェクト `signalarm`、https://signalarm.app/ ) で配信する LP・法務ドキュメント・API リファレンス・連携レシピ。`scripts/site/build.mjs` が Markdown を HTML 化して `tmp/site` を作り、末尾が `.web` の tag の push で `.github/workflows/pages-deploy.yml` が配信する (main へのマージだけでは公開しない。「配布とデプロイ」)。外部サービス向け API の公開ホスト `api.signalarm.app` は `scripts/api-proxy/` の Cloudflare Worker が Functions の `alarmsApi` へ中継する (方式: [ADR 0006](documents/adr/0006-api-domain-via-cloudflare-worker.md)。配信は末尾が `.server` の tag の push で動く `.github/workflows/api-proxy-deploy.yml`)。LP の検証は `bash ~/.agents/skills/landing-page-builder/scripts/verify-lp.sh --app-store-support --has-account docs/index.html`
- Functions の構成: アプリ向け API `appApi` (App Check トークンと Firebase Auth の ID トークンで認証。端末登録・API トークンの発行 / 失効・アラーム履歴・お問い合わせ。お問い合わせは `contactInquiries` に保存して Slack `#alarmify-notification` へ通知するため Secret `SLACK_BOT_TOKEN` を束ねる)、外部サービス向け API `alarmsApi` (Bearer = API トークン。`POST /v1/alarms` / `DELETE /v1/alarms/{id}`)、保持期間 (30 日) を過ぎたアラーム要求のうち Firestore の TTL ポリシーが消し残したものを消してアラートを出す `cleanupExpiredAlarms` (削除の主経路は TTL。[ADR 0008](documents/adr/0008-delete-expired-alarms-with-firestore-ttl.md))、アカウント削除の Callable `deleteAccount` とその掃除を完了させる `sweepDeletedAccountsHourly` (削除中の目印 `deletedAccounts/{uid}` がある間は `appApi` の書き込みを 410 で拒否し、目印は 2 時間後の sweep が最後の掃除と一緒に消す)、RevenueCat の webhook を受けて `users/{uid}.plan` を更新する `revenueCatWebhook` (Authorization ヘッダーの値は Secret `REVENUECAT_WEBHOOK_AUTHORIZATION`。設定手順と方式の選定は `documents/revenuecat-webhook.md` と [ADR 0005](documents/adr/0005-sync-plan-with-revenuecat-webhook.md)。無料枠の判定は `plan` と `proExpiresAt` から `effectivePlan` で決める)、Cloud Billing の予算通知 (Pub/Sub トピック `budget-alarmify-prod`) を Slack `#alarmify-notification` へ転送する `budgetAlertToSlack` (bot token は Secret `SLACK_BOT_TOKEN`。設定手順と方式の選定は `documents/budget-alert-slack.md` と [ADR 0007](documents/adr/0007-budget-alert-to-slack-via-pubsub-function.md))。push payload は `Alarmify/Shared/AlarmRequest.swift` の形式に揃え、`mutable-content` と `content-available` の切り替えは環境変数 `ALARMIFY_PUSH_DELIVERY` (`notification-service` / `background`) で行う
- Firebase 関連のファイル (`firebase.json`・`.firebaserc`・`firestore.rules`・`firestore.indexes.json`・`functions/`) は `firebase/` 配下にまとめる (bannzai/shoppinglist と同じ構成)。バックエンドは Firebase `alarmify-prod` (構成: `documents/adr/0001-firebase-backend.md`、DB の規約: `.claude/rules/firestore-db-rules.md`)。ローカルは `demo-alarmify` のエミュレータで動かし、デプロイは `--project prod` を明示する

## 秘匿情報

- public リポジトリのため、API キー・APNs の認証キー (.p8)・Apple ID・Team ID の実値をコミットしない。ローカルでは direnv の `.envrc` (git 管理外) に置く
- 唯一の例外は `Alarmify/GoogleService-Info.plist`。Firebase の iOS 用 API キーは秘密鍵ではなくクライアントの識別子で、バイナリからも取り出せるためコミットする。代わりに bundle id 制限・Firestore の全パス deny・Functions 側の ID トークン認証・App Check (#4) で守る (判断と引き受けるリスク: [ADR 0003](documents/adr/0003-commit-google-service-info-plist.md))
- RevenueCat の public API key は `Config.xcconfig` の `REVENUECAT_API_KEY` から Info.plist へ渡す。App Store 用の実キー (`appl_`) は gitignore した `Config.local.xcconfig` に置く (手順は `Config.xcconfig` のコメント)
