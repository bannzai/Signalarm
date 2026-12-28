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

## 本番で有効にする手順 (初回)

1. Secret `SIGNALARM_OWNER_API_TOKEN` を登録する。束ねている関数があるため、登録が済むまで `firebase deploy --only functions` は Functions 全体で止まる (`defineSecret` の仕様)

   ```sh
   # 値を対話で入力する (シェルの履歴に残さない)
   firebase functions:secrets:set SIGNALARM_OWNER_API_TOKEN --project prod
   ```

2. 実行 SA に Secret を読む権限を付ける (deployer は付与できない。`documents/functions-deploy.md`)

   ```sh
   gcloud secrets add-iam-policy-binding SIGNALARM_OWNER_API_TOKEN --project=alarmify-prod \
     --member=serviceAccount:functions-runtime@alarmify-prod.iam.gserviceaccount.com \
     --role=roles/secretmanager.secretAccessor
   ```

3. Functions をデプロイする (`gh workflow run functions-deploy.yml --ref main -f environment=prod`)。新しい関数 `crashlyticsNewFatalIssueToSignalarm` はここで初めて作られる。CI のデプロイ用 SA で作れなかった時 (既存の Pub/Sub トリガーの関数の初回作成は作れなかった。`documents/functions-deploy.md`) は、オーナーのアカウントでローカルから `make deploy-functions` を実行する
4. 新しい関数の Cloud Run サービスに、実行 SA の `roles/run.invoker` を付ける。イベントで起動する関数は、Eventarc が実行 SA の OIDC トークンで Cloud Run を呼ぶため、付けないと起動しない (2026-12-28 に、既存の `crashlyticsnewfatalissuetoslack` と `budgetalerttoslack` に実行 SA の `roles/run.invoker` が付いていることを `gcloud run services get-iam-policy` で確かめた)

   ```sh
   gcloud run services add-iam-policy-binding crashlyticsnewfatalissuetosignalarm --region=asia-northeast1 --project=alarmify-prod \
     --member=serviceAccount:functions-runtime@alarmify-prod.iam.gserviceaccount.com --role=roles/run.invoker
   ```

トークンを作り直した時は、手順 1 の `secrets:set` で新しい値を登録し、Functions をデプロイし直す (関数は起動時の版の値を読む)。

このトークンは 1Password の宣言 (`.env.1password.gcp`) を通さずに直接登録する。運営者が、いつでも作り直せる値として、1Password を経ずに置くと決めたため (2026-12-28)。ほかの Secret の登録の決まり (1Password を正にして同期する) は変えない。

## 同じ出来事で 2 回鳴らさない仕組み

- API に送るアラームの `id` を、出来事を表す鍵 (予算は「予算・集計期間・閾値」、クラッシュは「アプリ・issue」) から決める。API は同じ `id` の要求を置き換えとして扱うため、同じイベントが重ねて届いたり同時に処理されたりしても、鳴るのは 1 回
- 鳴り終わった後に同じ鍵でもう一度送ると、もう一度鳴る。予算は投稿済みの記録 (`budgetNotifications/{budgetId}`) で送り直しを防ぐ。アラームを鳴らした後にこの記録の書き込みが失敗した時だけ、次の予算通知 (数時間後) でもう一度鳴る

## 確認

- ユニットテスト: `firebase/functions/test/ownerAlarm.test.ts` (リクエストの形・失敗の扱い・クラッシュのイベントの処理)、`firebase/functions/test/budgetAlert.test.ts` の「予算の超過のアラーム」
- 本番で鳴ることは、予算の超過・新しいクラッシュが実際に起きるまで確かめられない。Secret の値が有効かは、同じトークンで `POST /v1/alarms` を 1 回送って確かめる
