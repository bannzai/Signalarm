# 本番の障害・予算の超過で運営者の iPhone のアラームを鳴らす

Signalarm の本番で次のどちらかが起きた時に、Slack `#alarmify-notification` への投稿に加えて、運営者 (bannzai) の iPhone のアラームを鳴らす。運営者が自分のアプリを自分で使う形で、利用者と同じ外部サービス向け API (`POST https://api.signalarm.app/v1/alarms`) を呼ぶ。

| 出来事 | 関数 | 鳴らす条件 |
| --- | --- | --- |
| 予算を使い切った | `budgetAlertToSlack` (`firebase/functions/src/lib/budgetAlert.ts`) | 予算通知の閾値が 100% 以上で、Slack に新しく投稿した時 (同じ月の同じ閾値では 1 回) |
| 新しい致命的なクラッシュ | `crashlyticsNewFatalIssueToSignalarm` (`firebase/functions/src/lib/crashAlarm.ts`) | Crashlytics が新しい fatal issue を見つけた時 |

- 鳴らす処理の本体は `firebase/functions/src/lib/ownerAlarm.ts`。`fire_in: 0` を送り、受け付けの約 30 秒後に鳴る (`docs/api.md` の「Lead time」)
- アラームは Slack の投稿に足す知らせで、Signalarm 自身 (API・push の配送) が落ちている時は鳴らせない。鳴らせなかった時は関数を失敗させず、ログ `owner alarm failed` に残す。Slack への投稿は今までどおり残す
- 50%・90% の予算の閾値、Crashlytics の regression・velocity では鳴らさない (急いで動く必要が無いか、同じ issue で繰り返し届き得るため)
- アラームは運営者のアカウントの月の件数 (無料プランは月 50 件) に数えられ、運営者の「鳴らさない時間帯」の設定にも従う。夜も鳴らしたい時は、アプリのトークンの設定で鳴らさない時間帯を外す

## Secret の登録 (初回と、トークンを作り直した時)

トークンは運営者の iPhone の Signalarm で発行したもの。Secret `SIGNALARM_OWNER_API_TOKEN` を束ねているため、登録が済むまで `firebase deploy --only functions` は Functions 全体で止まる (`defineSecret` の仕様)。

```sh
# 値を対話で入力する (シェルの履歴に残さない)
firebase functions:secrets:set SIGNALARM_OWNER_API_TOKEN --project prod

# 実行 SA に読む権限を付ける (deployer は付与できない。documents/functions-deploy.md)
gcloud secrets add-iam-policy-binding SIGNALARM_OWNER_API_TOKEN --project=alarmify-prod \
  --member=serviceAccount:functions-runtime@alarmify-prod.iam.gserviceaccount.com \
  --role=roles/secretmanager.secretAccessor
```

トークンを作り直した時は、同じ `secrets:set` で新しい値を登録し、Functions をデプロイし直す (関数は起動時の版の値を読む)。

## 確認

- ユニットテスト: `firebase/functions/test/ownerAlarm.test.ts` (リクエストの形・失敗の扱い)、`firebase/functions/test/budgetAlert.test.ts` の「予算の超過のアラーム」
- 本番で鳴ることは、予算の超過・新しいクラッシュが実際に起きるまで確かめられない。Secret の値が有効かは、同じトークンで `POST /v1/alarms` を 1 回送って確かめる
