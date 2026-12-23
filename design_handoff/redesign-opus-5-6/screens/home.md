# ホームと登録済みのアラーム

`Alarmify/ContentView.swift`

| 部品 | 見た目 | accessibilityIdentifier |
| --- | --- | --- |
| 設定 | 右上の歯車。面の上では ink | `open_settings` |
| 次に鳴るアラーム | ステータスバーの下まで signal の面。残り時間 → 時刻 → 日 → 題 → トークンの prefix の順 | `home_next_alarm` |
| 次に鳴るアラームが無い | 面を band に変え、26pt の文と signal のボタン | `home_next_alarm_empty`・`home_next_alarm_ring_test` |
| 注意 (権限が無い等) | 面の先頭。上に 2pt の fg の線、本文 17pt の太字、fg のボタン | `home_attention_*`・`home_attention_action_*` |
| 登録済みのアラーム | 面のすぐ下の行 | `home_scheduled_alarms` |
| 履歴の行 | 左の列に時刻 34pt と日付、右に題・結果・prefix | `home_history_*` |
| 履歴が無い / Pro の案内 | fg3 の行 | `home_history_empty` / `home_history_upgrade` |
| API トークン・連携レシピ | アイコン付きの行 | `account_api_tokens` / `open_recipes` |
| 登録済みの一覧の行 | 時刻 76pt、右に日付、下に題と danger の「アラームを取り消す」 | `scheduled_alarm_*`・`scheduled_alarm_cancel_*` |

描いていない状態:

- 次に鳴るアラームがある時の注意: 同じ部品を signal の面の下、登録済みの行の上に band の面で置く (時刻を押し下げない)
- 履歴の結果の長い文 (「この iPhone での登録に失敗しました: …」等): 題の下で折り返し、prefix は次の行に送る
- エラー (`home_error`・`home_sign_in_error`・`home_history_error`・`scheduled_alarms_error`・`history_all_error`): それぞれの今の位置に danger の 13pt
- すべての履歴 (Pro。`home_history_all`・`history_all`): ホームの履歴の行と同じ
- 登録済みが 0 件 (`scheduled_alarms_empty`): fg3 の行
