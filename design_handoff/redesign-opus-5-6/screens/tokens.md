# API トークンと鳴らさない時間帯

`Alarmify/APIToken/APITokenView.swift`

| 部品 | 見た目 | accessibilityIdentifier |
| --- | --- | --- |
| 発行した直後のトークン | 画面の先頭に signal の面。値 19pt、ink の「トークンをコピー」、薄い「完了」 | `api_token_secret`・`api_token_copy`・`api_token_dismiss_issued` |
| トークンの名前 / prefix / 日時 | 28pt / 15pt の等幅 / 13pt | `api_token_name_*` / `api_token_*` / `api_token_last_used_*` |
| 失効する | danger の枠のカプセル | `api_token_revoke_*` |
| 鳴らさない時間帯 | 月のアイコン付きの行 | `api_token_quiet_hours_*` |
| トークンをコピー | 補助ボタン。発行した直後のトークンでは、先頭の面に同じボタンがあるため、「完了」で閉じるまで出さない (今のアプリと同じ) | `api_token_copy_*` |
| curl | 端から端までの band。右上にコピー | `api_token_curl_copy_*`・`curl_example_fire_time` |
| レシピ | カプセルのチップ | `api_token_recipe_*` |
| 名前の入力 / 発行 | 下線だけの入力欄 / fg の主ボタン | `api_token_name` / `api_token_issue` |
| 時間帯のスイッチ | OS のスイッチを fg の色で | `quiet_hours_toggle` |
| 開始・終了 | 72pt の数字を押すと OS の時刻の選択を開く | `quiet_hours_start`・`quiet_hours_end` |
| タイムゾーン / 保存 | 行 / fg の主ボタン | `quiet_hours_time_zone` / `quiet_hours_save` |

描いていない状態:

- トークンが 2 つ以上: トークンごとに 6pt の band で区切って縦に並べる
- トークンが無い (`api_token_empty`): fg3 の行。エラー (`api_token_error`・`quiet_hours_error`・`quiet_hours_same_time`): 今の位置に danger の 13pt
- 値がこの iPhone に無いトークン: 「トークンをコピー」を出さず、curl の下に置き換えの注記 (`curl_example_placeholder_note`)
- 失効の確認 (`api_token_revoke_confirm`・`api_token_revoke_delete_alarms`・`api_token_revoke_keep_alarms`・`api_token_retry_cancel_alarms`): OS の確認のまま
