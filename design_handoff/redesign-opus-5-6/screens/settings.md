# 設定とお問い合わせ

`Alarmify/Settings/SettingsView.swift`・`Alarmify/ContactUs/ContactUsView.swift`

| 部品 | 見た目 | accessibilityIdentifier |
| --- | --- | --- |
| プラン / 今月の登録 | band の面に 34pt のプラン名と 46pt の回数 | `settings_plan` / `settings_monthly_usage` |
| Pro にアップグレード | signal の主ボタン | `settings_upgrade_button` |
| 権限 | 行 | `settings_permission_alarms`・`settings_permission_notifications` |
| アカウント ID | 13pt の等幅。中央を省略 | `settings_account_id` |
| Apple でサインイン | OS のボタンの角丸をカプセルに | `settings_sign_in_with_apple` |
| お問い合わせ・法務情報 | 行 | `settings_contact_us`・`settings_oss_licenses` |
| アカウントを削除 | 帯で区切った最後に danger の文字 | `settings_delete_account` |
| お問い合わせの種別 | 選ぶと太字とチェック | `contact_us_type_*` |
| 内容 / 返信先 | band の入力欄 / 下線だけの入力欄 | `contact_us_content` / `contact_us_email` |
| 送信 / メールアドレス | fg の主ボタン (入力が揃うまで 40%) / 行 | `contact_us_submit` / `contact_us_email_link` |

描いていない状態:

- Pro: プラン名を Pro にし、「Pro にアップグレード」を出さない
- 登録の上限に達した時 (`settings_monthly_usage_limit_reached`): 回数の下に danger の 13pt
- サインイン済み (`settings_apple_account`): ボタンの位置に行
- エラー (`settings_permission_error`・`settings_apple_sign_in_error`・`settings_delete_error`・`contact_us_error`): 今の位置に danger の 13pt
- 確認 (`settings_delete_confirm`・`settings_delete_manage_subscription`・`account_switch_confirm`・`account_switch_cancel`): OS の確認のまま
- 開発者メニュー (`debug_menu`): App Store 版に出ないため、行の見た目だけを揃える
