# ペイウォール

`Alarmify/Features/Purchase/PaywallPage.swift`。iPhone の 390×844 で 1 画面に収まる。

| 部品 | 見た目 | accessibilityIdentifier |
| --- | --- | --- |
| 見出しと説明 | signal の面 | なし |
| 閉じる | 面の右上。丸い地をやめ、押せる範囲は 48 | `paywall_close_button` |
| Pro でできること | 罫線で区切った 4 行 | なし |
| 年額 / 月額 | 縦並びから横並びの 2 枚に変える。選択中は 2pt の fg の枠と raised の地 | `paywall_yearly_button` / `paywall_monthly_button` |
| 続ける | fg の主ボタン | `paywall_continue_button` |
| サインインが必要なこと | 12pt の fg2 | `paywall_sign_in_with_apple_required` |
| 復元・法務のリンク | 1 行に並べ、入らない時は折り返す | `paywall_restore`・`paywall_specified_commercial_transaction_act_link` |

描いていない状態:

- 価格を取得できない時 (`paywall_reload_offering`): 2 枚のプランの位置に今と同じ文と補助ボタン
- 購入の処理中: 続けるボタンの中に ProgressView
- 開いた理由ごとの説明文 3 種: 同じ位置で文だけが変わる
- 大きな文字サイズ: プランを縦に並べる
