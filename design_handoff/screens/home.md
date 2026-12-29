# ホーム

アートボード: `HomeDark` / `HomeLight`。現在の `ContentView` を置き換える。技術検証用のセクション (APNs / FCM トークン・配送先の登録) は開発者メニューへ移す。

## 構成

1. ナビ: large title `Signalarm`、右上に設定 (歯車 22、`accentText`)
2. **警告** カード (アラームが鳴らない理由がある時だけ、理由ごとに 1 枚。アラームの権限 → 通知の権限 → 端末の登録の失敗の順。枠 `accentLine`、18 余白)
   - 文: 先頭に警告のアイコン (`exclamationmark.triangle.fill`、`accentText`) + 理由 (15 `fg`)。通知の権限のカードだけ、理由の下に通知が要る理由 (13 `fg2`) を足す
   - ボタン (48 高、幅いっぱい): 権限をまだ聞いていない時は主ボタン `Allow alarms` / `Allow notifications` で、その場で権限を求める。拒否済みなら副ボタン `Open Settings`、端末の登録の失敗なら副ボタン `Try again`
3. **新機能のお知らせ** の行 (リリースノートの版が最後に読んだ版より大きい間だけ。枠 `hair`): eyebrow `New feature` + 機能の題 (17 `fg`)、右にシェブロン → 新機能の説明の画面を全画面で開く。説明の画面を閉じると出なくなる
4. **次に鳴るアラーム** カード (枠 `accentLine`、18 余白)
   - 1 行目: eyebrow `Next alarm` (左) / `Rings in 9h 12m` (右、13 `fg3`。`Text(fireDate, style: .relative)`)
   - 2 行目: 時刻 `07:30` (等幅 56/60 medium、tabular) + 日付 `Tomorrow` (17 `fg2`。`.dateTime` の相対表記。今日 / 明日以外は `Sep 14`)
   - 3 行目: タイトル 20 semibold (外部サービスの文字列をそのまま。無ければ `Untitled alarm` を `fg3`)
   - 4 行目: トークンの prefix チップ (`accentSoft` の地、等幅 11)。送信元のトークンが分かる時だけ出し、サービス名はここに出さず API トークンの画面で出す
   - 空状態: 同じカードに `No upcoming alarms` (17 `fg3`) と `Ring a test alarm in 1 minute` の副ボタン (48 高、幅いっぱい) を置く。カードの枠は `hair`。余白とボタンの高さは警告のカードと同じ値にし、ボタンの左右の端をそろえる
5. **登録済みのアラーム** の行: 時計のアイコン + `Scheduled alarms`、右に件数 + シェブロン → 登録済みのアラームの一覧
6. **Recent alarms** セクション。見出しの右に操作は置かない (テストアラームの登録は次に鳴るアラームの空状態の副ボタンだけにする。#140)
   - 行 (12×16): タイトル 17 semibold (1 行、末尾省略) / 2 行目に日時 (13 `fg3`) + prefix (等幅 11) / 右端に状態 (13 medium `fg3`)
   - 状態の文言は `ContentView.historyStatusText` の既存の分岐をそのまま使う (Rang / Scheduled on this iPhone / Canceled / Waiting for this iPhone / Failed on this iPhone …)。失敗系は `destructive` ではなく `fg3` のまま文言で伝える
   - 末尾の行: 無料プランで履歴の行が 1 件以上あれば `See older alarms with Pro` (15 `fg3`) + シェブロン → ペイウォール (`.alarmHistory`)。Pro の時と、履歴が 0 件の間は表示しない
   - 空状態: `No alarms yet`。読み込み中は `ProgressView`、サインインの途中は `ProgressView` + `Signing in…`
7. **Connect** セクション: `API tokens` (鍵のアイコン、右に件数) と `Integration recipes` (プラグのアイコン) の 2 行。既存の `NavigationLink` 先はそのまま

## 確定コピー

| 要素 | en | ja |
| --- | --- | --- |
| 警告 (アラームの権限) | Alarm permission is off, so alarms from your services won't ring | アラームが許可されていないため、サービスからのアラームが鳴りません |
| 警告 (通知の権限) | Notifications aren't allowed, so alarms from your services won't ring | 通知が許可されていないため、サービスからのアラームが鳴りません |
| 通知が要る理由 | Alarm requests from your services reach this iPhone as notifications | サービスからのアラームの依頼は、通知としてこの iPhone に届きます |
| 警告 (端末の登録の失敗) | This iPhone couldn't be registered to receive alarms: (エラー) | この iPhone をアラームの受信先として登録できませんでした: (エラー) |
| 権限を求めるボタン | Allow alarms / Allow notifications | アラームを許可する / 通知を許可する |
| 設定を開くボタン / 登録をやり直すボタン | Open Settings / Try again | 設定を開く / もう一度試す |
| 新機能のお知らせ | New feature / You can now choose the alarm sound | 新機能 / アラーム音を選べるようになりました |
| eyebrow | Next alarm | 次に鳴るアラーム |
| 残り時間 | Rings in 9h 12m | 9 時間 12 分後に鳴ります |
| 日付 | Tomorrow | 明日 |
| 空状態 | No upcoming alarms | 次に鳴るアラームはありません |
| 登録済みのアラームの行 | Scheduled alarms | 登録済みのアラーム |
| サインインの途中 | Signing in… | サインインしています… |
| セクション | Recent alarms / Connect | 直近のアラーム / 連携 |
| Pro 行 | See older alarms with Pro | それより前の履歴は Pro で見られます |
| Connect 行 | API tokens / Integration recipes | API トークン / 連携レシピ |
