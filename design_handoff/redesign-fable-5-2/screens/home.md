# ホーム

今の実装: `Alarmify/ContentView.swift`。出す情報 (次に鳴るアラーム・登録済みのアラームへの行・直近の履歴・API トークンと連携レシピへの行) と進む先は変えない。

アートボード: `HomeDark` / `HomeLight`

## 構成 (上から)

1. 上端の行: 左に「Signalarm」(幅広の太字 22)、右に設定のボタン (`open_settings`)
2. 次に鳴るアラームの帯 (`home_next_alarm`): 画面の幅いっぱいの橙の塗り。「Next alarm」のラベルと「Rings in …」、時刻 (幅広 84)、日付、アラームの題、送信元のトークンの prefix の札。文字は黒
3. 「Scheduled alarms」の行 (`home_scheduled_alarms`): 件数と矢印
4. 「Recent alarms」: 1 件 1 行の時刻表。左の列 (幅 92) に時刻と日付、右の列に題・状態・送信元の prefix
5. 「Older alarms are kept in Pro」の行 (`home_history_upgrade`。無料プランの時)。Pro では今と同じく全件への行 (`home_history_all`)
6. 「Connect」: 「API tokens」(`account_api_tokens`) と「Integration recipes」(`open_recipes`) の行

## 今からの見た目の差

- 次に鳴るアラームを、カードの中の等幅 56 の時刻から、橙の帯の幅広 84 の時刻にした。橙の塗りはアプリの中でここ (と路線図の終点) だけ
- 履歴をカードの中の行から、時刻の列をそろえた時刻表にした
- カードの囲みを全てやめ、罫線を画面の端まで引いた

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。`home_history_\(entry.id)` は時刻表の 1 行に付ける。

## 描いていない状態

- 次に鳴るアラームが無い時 (`home_next_alarm_empty`・`home_next_alarm_ring_test`): 橙の帯を使わず、地の上に罫線で区切った同じ高さの枠を置き、今の文言とテストアラームの副ボタンを出す (鳴るものが無い時に橙を出さない)
- 注意の表示 (`home_attention_\(…)`・`home_attention_action_\(…)`): 帯の上に、左に太さ 2 の `signalText` の線を引いた行として出す。塗りは使わない
- エラー (`home_error`・`home_history_error`・`home_sign_in_error`) と空の履歴 (`home_history_empty`): セクションの中の 1 行として `paperTertiary` (エラーは `destructive`) の文字で出す
- 登録済みのアラームの一覧 (`scheduled_alarm_\(…)`・`scheduled_alarm_cancel_\(…)`・`scheduled_alarms_empty`・`scheduled_alarms_error`) と履歴の全件 (`history_all`・`history_all_error`): 押し込んで進む画面の頭 (戻るボタン + 幅広の題 30) と、ホームと同じ時刻表の行を使う。取り消しは `destructive` の枠の丸ボタン
