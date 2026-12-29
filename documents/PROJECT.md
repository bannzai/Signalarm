# Signalarm (開発コードネーム: Alarmify)

外部サービスからの HTTP リクエスト (Webhook / REST API) を契機に、ユーザーが操作していない iPhone の AlarmKit アラームを登録・更新する iOS アプリ。「Anything → Signalarm API → iPhone → AlarmKit」。

- 企画の起点: https://github.com/bannzai/IdeaMemo/issues/194 (先行事例 PushWard / Wakey / Pealo / Alarm Friend の調査と、実現方式の検証計画)
- 製品名は「Signalarm」(2026-09-04 決定。App Store Connect のアプリレコードはこの名前で作成済み、app id 6808548984。候補の確認結果: https://github.com/bannzai/Alarmify/issues/14#issuecomment-5537519985 )。「Alarmify」は開発コードネームで、App Store に「Alarmify™」(Spotify 連携の目覚まし) が存在し類似名も複数あるため製品名には使わない。利用者の目に触れる名称 (ストア表示名・LP・法務ドキュメント・アプリ内表示・push の通知タイトル・アラームの既定タイトル) と GitHub のリポジトリ名 (`bannzai/Signalarm`。2026-10-28 に `bannzai/Alarmify` から変更、#82) は Signalarm、コード・bundle id (`com.bannzai.Alarmify`)・App Group・ターゲット名・スキーム名・profile 名はコードネームのまま使う (Cloudflare Pages のプロジェクト名と Worker 名は製品名の `signalarm` / `signalarm-api`)

## コンセプト

公開ドメインは `signalarm.app` (LP・法務ドキュメント・API リファレンス。Cloudflare Pages)、外部サービス向け API は `api.signalarm.app` (Cloudflare Worker が Functions の `alarmsApi` へ中継する。[ADR 0006](adr/0006-api-domain-via-cloudflare-worker.md)) に決定した (2026-09-12、#56。Cloudflare Registrar で購入済み)。

通知ではなく「本物のアラーム」を、任意の外部イベントから鳴らす。

- AlarmKit (iOS 26+) のアラームはサイレントモード・集中モードを突破し、ロック画面に表示され、アプリを閉じていても鳴る。push 通知にはできないことが差別化の核
- 競合調査 (2026-09-02) の結論: 「汎用 Webhook / API × AlarmKit の本物のアラーム」を組み合わせた既存アプリは見つからなかった。AlarmKit 採用アプリ (Beacon、Pealo) はカレンダー連携専用、汎用 Webhook アプリ (PushWard、Echobell、AssistantPager、Pushcut、Pushover) は通知・Live Activity・自動音声電話で代替している
- 一言説明: 「外部サービスから HTTP リクエストを送り iPhone の本物のアラームを指定時刻に鳴らす」

## ターゲット

- オンコールのエンジニア (CI・監視・デプロイ完了をアラームで受けたい)
- Home Assistant 等のホームオートメーション利用者 (侵入検知・センサーのイベントで iPhone を鳴らしたい。Home Assistant コミュニティに「サーバー → iPhone の実アラーム」の要望スレッドが複数ある)
- カレンダー・cron 等のサーバー側の予定でアプリを開かずに起こされたい人

## コア体験

1. **セットアップ**: アプリでアラームの権限を許可し、API トークンを発行する (アカウントは Firebase Auth の匿名認証で自動作成し、Firebase Auth の keychain 永続化で同じ端末の再インストールを跨ぐ。匿名のままでも使い続けられ、複数の iPhone を 1 つのアカウントにまとめたい時や機種変更で引き継ぎたい時に任意で Sign in with Apple する。2 台目の追加には Pro が要るため、Pro の購入時は Sign in with Apple を必須にする (ペイウォールの購入ボタンで未連携なら購入の前にサインインを求め、統合先が既に Pro なら購入しない。メールアドレスと氏名は要求しない。求めるのは購入時だけで、購入の復元と、匿名のまま Pro を購入済みのユーザーには求めない)。Sign in with Apple をしていない端末の買い替えは、新端末で新しい無料ユーザーになりトークンを発行し直す)
2. **外部から呼ぶ**: 任意のサービスが `POST /v1/alarms` に `fire_at` と `title` を送る。バックエンドがユーザーの端末へ push を配送し、iPhone 側が AlarmKit にアラームを登録する。ユーザーは何もしない
3. **鳴る**: 指定時刻に AlarmKit のアラームが鳴る。取り消し・再スケジュールも API から行える
4. **履歴** (Pro): どのサービスからいつアラームが登録・発火したかをアプリで確認できる
5. **音で聞き分ける** (1.1、2026-12-29 公開): アプリに登録した音声ファイル (30 秒まで。Signalarm のサーバーには送らない) を、アプリの既定・API トークンごと・要求ごと (`sound`) のアラーム音に選べる。無料でも使える。利用者の要望から足した (#340)

## 技術方針

- iOS 26+ 専用。SwiftUI + AlarmKit。Xcode プロジェクトは直接管理する ([ADR 0002](adr/0002-manage-xcode-project-directly.md))
- バックエンドは Firebase (Cloud Functions gen2 + Firestore + Firebase Auth + FCM + App Check)。決定の経緯と代替案 (Cloudflare Workers 等) の比較は [ADR 0001](adr/0001-firebase-backend.md)。GCP プロジェクトは `alarmify-prod` (asia-northeast1)
- サーバー → iPhone の配送経路は Notification Service Extension (visible push + `mutable-content: 1`。Functions の `ALARMIFY_PUSH_DELIVERY` の既定値 `notification-service`) を採用する (2026-12-12 に owner が決定。https://github.com/bannzai/Signalarm/issues/13#issuecomment-7644481418 )。iOS 側は経路に関わらず `AlarmRequest` → `AlarmKitScheduler.apply` の 1 経路に正規化する (`.claude/rules/ios-alarmkit-constraints.md`)。候補の 3 方式と判断基準は https://github.com/bannzai/IdeaMemo/issues/194 、方式ごとの検証結果は #13 のコメントにある
  1. Notification Service Extension: 採用。実機 (TestFlight build 8、iOS 26) + 実 APNs + 本番バックエンドで、外部からの `POST /v1/alarms` が指定時刻に AlarmKit のアラームとして鳴った (2026-09-12、2 回)。理由は、3 方式のうち実機で発火まで確認できた唯一の方式であること。2 回ともアプリを前面に出した状態で、App terminated / Device locked / Low Power Mode での確認は #14 の実機 QA で行う
  2. Silent / Background Push (`content-available: 1`): 未検証。Apple は background push の配送を保証せず、遅延・間引きがあると説明しているため唯一の経路にはしない (https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app )。受信処理 (`AppDelegate.application(_:didReceiveRemoteNotification:)`) と `ALARMIFY_PUSH_DELIVERY=background` の切り替えを残すか消すかは未決 (#13)
  3. Live Activity / ActivityKit Remote Push: 未検証・未実装。配送経路を Notification Service Extension で確定したため、検証を進めていない
- 2026-09-02 の雛形検証 (simulator iOS 26.5): app 本体からの AlarmKit 権限取得・登録は動作。`xcrun simctl push` の visible push は届いたが Notification Service Extension のプロセスは起動しなかった (ログに extension の記録なし)。Extension 経路の検証は実機 + 実 APNs で行う
- 課金は RevenueCat。Analytics は MVP では導入しない。クラッシュの検知には Crashlytics を使い、アラートは Cloud Functions で Slack `#alarmify-notification` へ転送する (#119)
- 参考実装: bannzai/mementomorning (AlarmKit の基盤・規約の取り込み元)、bannzai/Pilll (AlarmKit 利用)

## 課金設計 (Freemium + サブスクリプション)

競合の価格帯: Pushover $4.99 買い切り、Pushcut Pro 年 $17.99、PushWard Pro 年 $23.99 / Lifetime $99、Echobell 年 ¥3,000。AlarmKit 採用の Beacon は年 €35 で Hacker News に反発され年 $15 へ値下げした (個人向けツールの支払い上限の実測値)。

| 層 | 内容 | 狙い |
| --- | --- | --- |
| 無料 | API トークン 1 つ・月 50 回までのアラーム登録・受信端末 1 台 (最後に登録した端末。#255)・アプリ内からのテストアラーム | 「Webhook で本物のアラームが鳴る」体験を完全に試せる線 |
| Pro (年 $14.99 目安。月額は $1.99〜2.99 目安) | 複数トークン (サービス別)・月 1000 回までの登録・アラーム履歴・登録済みの全端末 (上限 20 台) への配送 | サーバー側で価値を出す機能を Pro に寄せ、サブスクに値する理由を明確にする |

価格の確定と RevenueCat の商品設定は公開前チェックリストで扱う。プラン別の端末数・端末の紐付け方 (Sign in with Apple)・配送先と失効時の挙動・採算の試算は 2026-09-13 に決めた。

https://github.com/bannzai/Alarmify/issues/90#issuecomment-5651147821

## 競合の実測 (2026-09-02、iTunes Search API)

| アプリ | 価格 | US 評価 | AlarmKit | 備考 |
| --- | --- | --- | --- | --- |
| PushWard | Free / Pro 年 $23.99 / Lifetime $99 | 新規 (0 件) | × (Live Activity) | Webhook → Live Activity。連携 20 以上 |
| Echobell | Free / 年 ¥3,000 | 4.5 (2 件) | × (自動音声電話でサイレント突破) | Grafana / IFTTT / Home Assistant 対応 |
| Pushcut | Free / Pro 年 $17.99 | 4.40 (536 件) | × | Webhook → ショートカット起動 |
| Pushover | $4.99 買い切り | 4.84 (3,583 件) | × | 開発者に人気の通知 API |
| Beacon: Calendar Alarms | Free / 年 $15 | 4.24 (17 件) | ○ | カレンダー専用 |
| Pealo | Free + サブスク | 新規 | ○ | カレンダー専用 |
| PagerDuty 等のオンコール SaaS | 月 $21〜41 / ユーザー | 4.83 (5,229 件) | × (電話発信) | 企業向け。個人には過剰 |

需要シグナルの詳細 (Hacker News の Beacon スレッド、Home Assistant コミュニティの要望) と調査の全文は https://github.com/bannzai/IdeaMemo/issues/194 のコメントに記録している。
