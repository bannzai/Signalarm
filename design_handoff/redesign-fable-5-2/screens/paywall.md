# ペイウォール

今の実装: `Alarmify/Features/Purchase/PaywallPage.swift`。出す情報 (文脈ごとの見出しと説明・利点の 4 行・年額と月額・購入のボタン・Sign in with Apple が要ることの注記・自動更新の説明・復元と法務情報へのリンク) と操作は変えない。アートボードは設定から開いた時の文脈。

アートボード: `PaywallDark` / `PaywallLight`

## 構成 (上から)

1. 閉じるボタン (`paywall_close_button`。右上)
2. 「Signalarm Pro」のラベル (`signalText`)、見出し (幅広の太字 30)、説明文
3. 利点の 4 行: アイコンと文を罫線で区切る
4. プラン: 年額と月額を横に 2 つ並べる。名前 (幅広の大文字)・価格 (幅広の太字 26)・期間・補足。年額に「Best value」の札。選択中は `paper` の太さ 2 の枠と塗りの丸
5. 購入のボタン (`paywall_continue_button`。主ボタン)、Sign in with Apple の注記 (`paywall_sign_in_with_apple_required`)、自動更新の説明
6. 下端のリンク: Restore (`paywall_restore`)・Terms・Privacy・Legal notice (`paywall_specified_commercial_transaction_act_link`)。下線付きの文字で、押せる高さは 44

## 今からの見た目の差

- プランを縦に積んだ 2 枚のカードから、横に並べた 2 つの枠にして、価格を大きく見比べられるようにした
- 選択中のプランを橙の枠から文字色の太い枠にし、橙は「Signalarm Pro」のラベルと「Best value」の札の文字と枠だけにした
- 購入のボタンを橙の塗りから文字色の塗りにした

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。プランの 2 つの枠は今のプランカードと同じ要素で、`paywall_yearly_button` と `paywall_monthly_button` をそのまま付ける。

## 描いていない状態

- 価格を取れない時 (`paywall_reload_offering`): プランの枠の場所に、今の文言と再読み込みの副ボタンを出す。価格の固定値は置かない
- ほかの文脈 (トークンの上限・履歴・端末の追加) の見出しと説明: 文言だけ今のとおりに変わる
- 購入・復元の処理中とエラー: 今の表示のまま、色だけ `tokens.md` に合わせる。購入中に主ボタンの上に出す `ProgressView` の色は、今の `onSignal` から `night` に変える (主ボタンの塗りが橙から文字色 `paper` に変わり、ライトでは `onSignal` の黒が塗りと見分けられなくなるため)
