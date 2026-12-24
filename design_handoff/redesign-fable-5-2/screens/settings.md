# 設定

今の実装: `Alarmify/Settings/SettingsView.swift`。出す情報 (プラン・今月の登録数・権限・Account ID・Sign in with Apple・お問い合わせ・法務情報・アカウントの削除) と操作は変えない。

アートボード: `SettingsDark` / `SettingsLight`

## 構成 (上から)

1. 頭: 戻るボタンと題「Settings」
2. 「Plan」: 「Plan」(`settings_plan`) と「Alarms registered this month」(`settings_monthly_usage`) の行、その下に「Upgrade to Pro」(`settings_upgrade_button`。主ボタン)
3. 「Permissions」: 「Alarms」(`settings_permission_alarms`) と「Notifications」(`settings_permission_notifications`) の行
4. 「Account」: Account ID (`settings_account_id`。等幅)、Sign in with Apple (`settings_sign_in_with_apple`) と説明文、「Contact Us」(`settings_contact_us`) の行
5. 「Legal」: 4 つの行 (`settings_oss_licenses` を含む)
6. 「Delete Account」(`settings_delete_account`): 余白を空けた先の、`destructive` の文字の行

## 今からの見た目の差

- セクションごとのカードをやめ、ラベル + 罫線の行にした
- 「Upgrade to Pro」を橙の塗りから文字色の塗りにした
- Sign in with Apple は `SignInWithAppleButton` の標準の見た目のまま、形だけ丸 (`.clipShape(Capsule())`)。配色は今と同じく地と反対の色 (ダークで白、ライトで黒) を選ぶ

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。`debug_menu` は今と同じ条件 (DEBUG / TestFlight) で「Legal」の下に行として出す。

## 描いていない状態

- Apple アカウントに連携済みの表示 (`settings_apple_account`)・連携のエラー (`settings_apple_sign_in_error`)・権限のエラー (`settings_permission_error`)・上限に達した時 (`settings_monthly_usage_limit_reached`): 行の下の補足の文字 (13) として出す。エラーと上限は `destructive`
- アカウントの切り替えの確認 (`account_switch_confirm`・`account_switch_cancel`)・削除の確認 (`settings_delete_confirm`・`settings_delete_manage_subscription`): システムの確認ダイアログとシートのまま。シートの地は `night`
- 削除の失敗 (`settings_delete_error`): 確認の中ではなく、今と同じく設定の画面の「Delete account」の行の下に `destructive` の補足の文字 (13) で出す
- お問い合わせ (`Alarmify/ContactUs/ContactUsView.swift`): 頭は押し込んで進む画面と同じ。入力欄は下線だけ (本文の `TextEditor` は `hairlineStrong` の枠・角丸 6)、種別の選択は標準の `Picker`、送信は主ボタン
