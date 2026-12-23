# ペイウォール

アートボード: `PaywallDark`・`PaywallLight` (設定から開いた時、価格の読み込み後、年額を選んだ状態、Apple 未連携)。文言・並び・購入の動きは今の `Alarmify/Features/Purchase/PaywallPage.swift` のまま。

- 閉じる (`paywall_close_button`): inset の面の 32pt の丸
- 4 つの特典を、縦の箇条書きから 2 列 × 2 段のタイルに変える (アイコンの台 + 文)
- プランのカード (`paywall_yearly_button`・`paywall_monthly_button`): 選んだカードは tint の面と 2pt の accent の縁、ラジオはオレンジの塗りの丸にチェック。「おすすめ」はオレンジの塗りのチップ
- 価格: アートボードの `[年額の価格]`・`[月額の価格]`・`[月額換算の価格]` は、RevenueCat の `localizedPriceString`・`localizedPricePerMonth` が入る位置を示す仮の文字。アプリは今と同じく SDK が返す文字列をそのまま出し、価格を書き込まない
- 続ける (`paywall_continue_button`) はカプセルの主ボタン。その下の Sign in with Apple の注記 (`paywall_sign_in_with_apple_required`)・自動更新の注記・フッターのリンク (`paywall_restore`・利用規約・プライバシー・`paywall_specified_commercial_transaction_act_link`) は今の順のまま
- 読み込み中 (ProgressView)・読み込めなかった時のカード (`paywall_reload_offering`) はアートボードに描いていない。読み込めなかった時のカードは panel の面に文と副ボタン
