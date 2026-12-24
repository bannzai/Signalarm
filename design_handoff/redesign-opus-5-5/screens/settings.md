# 設定・お問い合わせ

アートボード: `SettingsDark`・`SettingsLight` (無料プラン、Apple 未連携、通知が拒否の状態)、`ContactUsDark`・`ContactUsLight`。セクションの並びと遷移は今の `Alarmify/Settings/SettingsView.swift`・`Alarmify/ContactUs/ContactUsView.swift` のまま。

## 設定

- プラン (`settings_plan`) の値をカプセルの札にする (無料 / Pro (日付 まで) / Pro)
- 今月のアラームの登録 (`settings_monthly_usage`) の「12 / 50 件」の下に進捗バーを足す。値は今の 2 つの数から作り、上限に達した時はバーと数を danger にする。取得できない時・読み込み中はバーを出さない
- Pro にアップグレード (`settings_upgrade_button`) はカードの中の主ボタン
- 権限の 2 行 (`settings_permission_alarms`・`settings_permission_notifications`) の先頭にアイコンの台を置き、「拒否」の値だけ danger にする (今は値の色を変えていない)
- Sign in with Apple (`settings_sign_in_with_apple`) はシステムのボタンのまま (角丸だけカプセルに合わせ、`.signInWithAppleButtonStyle` は今のまま)。アートボードのボタンの文言は Apple の部品が出す文の見本
- アカウントを削除 (`settings_delete_account`) は、カードの中の行から、縁だけのカプセルの danger のボタンに変える
- Apple と連携済みの時は、Sign in with Apple のボタンの代わりに連携済みの行 (`settings_apple_account`) を、先頭にアイコンの台を置いた行で描く
- 上限に達した時の注記 (`settings_monthly_usage_limit_reached`) は進捗バーの下に danger の文字で置く
- 削除・権限・Sign in with Apple の失敗 (`settings_delete_error`・`settings_permission_error`・`settings_apple_sign_in_error`) は、今と同じ位置に danger の文字の注記で置く
- アラート (アカウントの削除・削除済み・アカウントの切り替え) はシステムの部品のまま

## お問い合わせ

- 種別の 3 行 (`contact_us_type_<rawValue>`) を、横に並ぶ 3 つのカプセルの選択ボタンに変える。選んだものはオレンジの塗りとチェック。行からボタンへの形の変更で、識別子はそのまま使える
- 内容 (`contact_us_content`) と返信先 (`contact_us_email`) の入力欄は panel の面・縁 hair2・角丸 20 / 16
- 送信 (`contact_us_submit`) は主ボタン。送信中は主ボタンの中に ProgressView を出し、失敗 (`contact_us_error`) はボタンの下 (今と同じ位置) に danger の文字で置く。メールで問い合わせる (`contact_us_email_link`) は先頭にメールのアイコンの台を置いた行
