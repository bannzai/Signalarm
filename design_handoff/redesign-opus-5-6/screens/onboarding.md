# オンボーディング (4 画面)

`Alarmify/Onboarding/OnboardingView.swift`。画面の順序・権限を求める順・進み具合の表示は今のまま。

| 部品 | 見た目 | accessibilityIdentifier |
| --- | --- | --- |
| 進み具合 | 角を丸めない 4 本の線。済んだ分は fg | なし |
| 1: 流れの図 | 縦に積んだ 3 本の帯。下へ行くほど強くなり、最後の「この iPhone が鳴る」だけ signal の面 | なし |
| 1: はじめる | fg の主ボタン | `onboarding_get_started` |
| 2・3: 許可の説明 | カードをやめ、罫線で区切った 21pt の 3 行。右端にチェック | なし |
| 2: アラームを許可 | signal の主ボタン | `onboarding_allow_alarms` |
| 3: 通知を許可 | signal の主ボタン | `onboarding_allow_notifications` |
| あとで | 文字だけのボタン | `onboarding_not_now` |
| 4: トークンの値 | 罫線の下に 19pt の等幅 | `onboarding_token_secret` |
| 4: コピー (トークン / curl) | 見出しの行の右端の文字ボタン | `onboarding_token_copy` / `onboarding_curl_copy` |
| 4: 鳴る時刻の注記 | curl の帯の下の 13pt | `curl_example_fire_time` |
| 4: 同じリクエストを送る | signal の主ボタン | `onboarding_send_usage_example` |
| 4: 送信後のカウントダウン | signal の面に 132pt の残り時間。主ボタンは fg の「ホームへ」に代わる | `onboarding_usage_example_time` |
| 4: ホームへ | 送信前は文字だけのボタン | `onboarding_go_home` |

描いていない状態:

- 権限を拒否した後の「設定で許可」(`onboarding_open_settings`・`onboarding_open_notification_settings`): 許可のボタンと同じ位置・同じ signal の主ボタン
- トークンの発行中: トークンの位置に ProgressView。発行の失敗 (`onboarding_token_error`・`onboarding_token_retry`): 同じ位置に danger の 13pt と補助ボタン
- あとで発行する (`onboarding_issue_later`): 「ホームへ」と同じ文字だけのボタン
- 権限・送信の失敗 (`onboarding_error`): ボタンの上に danger の 13pt
