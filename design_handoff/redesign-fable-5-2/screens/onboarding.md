# オンボーディング (4 画面)

今の実装: `Alarmify/Onboarding/OnboardingView.swift`。画面の順序 (コンセプト → アラームの許可 → 通知の許可 → 最初の API トークン)・文言・ボタンの動きは変えない。

アートボード: `Main` / `OnboardingConceptLight`、`OnboardingAlarms*`、`OnboardingPush*`、`OnboardingToken*`

## 共通の構成 (上から)

1. 上端の行: 左に段階のラベル (コンセプトは「Signalarm」、ほかは「Step n of 3」。`signalText` の幅広の大文字)、右に進捗の 4 つの点 (`ProgressSegments`。今いる画面だけ横に長い。今は画面の幅に並ぶ高さ 3 の橙の線)
2. 見出し (幅広の太字 36) とリード文 (17、`paperSecondary`)
3. 画面ごとの中身
4. 下端: 主ボタン (文字色の塗りの丸ボタン) と、その下のテキストのボタン

## 画面ごとの中身

| 画面 | 中身 | 今からの見た目の差 |
| --- | --- | --- |
| コンセプト | 縦の路線図。3 つの駅 (Your service → Signalarm API → This iPhone rings) を縦の線でつなぐ。終点だけ橙の塗りの丸 | 今も縦の流れ図 (アイコンを太さ 1 の線でつなぐ)。各駅を直径 44 の丸で囲み、終点だけ橙の塗りにして「鳴る」場所を示した |
| アラームの許可 | 「What alarms can do」の見出しと、チェック付きの 3 行を罫線で区切る | カードの囲みをやめ、罫線だけにした |
| 通知の許可 | 「What push is used for」の見出しと、チェック付きの 3 行 | 同上 |
| 最初の API トークン | 橙の線 (太さ 2) の下に「Token」のラベル・平文のトークン・「Saved on this iPhone」と「Copy」、その下に curl のコードの紙片と、いつ鳴るかの注記 | トークンのカードをやめ、橙の線 1 本でこの画面の主役であることを示す |

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。`onboarding_get_started`・`onboarding_allow_alarms`・`onboarding_allow_notifications`・`onboarding_not_now`・`onboarding_token_secret`・`onboarding_token_copy`・`onboarding_usage_example_time`・`onboarding_send_usage_example`・`onboarding_go_home` は同じ要素にそのまま付ける。

## 描いていない状態

- 権限を拒否した後の表示 (`onboarding_open_settings`・`onboarding_open_notification_settings`): 主ボタンの文言と動きは今のまま、形だけ主ボタンに合わせる
- エラー (`onboarding_error`・`onboarding_token_error`) と再試行 (`onboarding_token_retry`): 文字を `destructive`、再試行を副ボタン (枠の丸ボタン) にする
- トークンの発行を待つ間: 今の `ProgressView` のまま
