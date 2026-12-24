# オンボーディング (4 画面)

アートボード: `OnboardingConcept`・`OnboardingAlarms`・`OnboardingPush`・`OnboardingToken`・`OnboardingTokenSent` (それぞれ Dark / Light)。画面の数・順序・文言・ボタンの動きは今の `Alarmify/Onboarding/OnboardingView.swift` のまま。

## 共通

- 上端の `ProgressSegments` は 4 本の太さ 4pt のバーにし、右に等幅で `01 / 04` の位置を添える (位置の表示は新しい装飾で、文言のキーは足さない。数字だけのため翻訳は要らない)
- eyebrow (Signalarm・ステップ N / 3) は等幅ラベル、見出しは 30pt bold、リード文は 16pt
- 主ボタンはカプセル形の 54pt、副ボタン (あとで・ホームへ) は文字だけの 44pt。副ボタンの無い画面は今と同じく 44pt の空きを残す

## コンセプト

- 3 つのノード (あなたのサービス → Signalarm API → この iPhone が鳴る) を、カードの縦積みから「丸いアイコン + 破線の線」の縦のタイムラインに変える。最後のノードはオレンジの塗りの丸と外側のにじみで目立たせる
- `onboarding_get_started` はそのまま

## アラームの許可・通知の許可

- 許可の説明のカードは、44pt のアイコンの台 + 見出し + チェックの丸 3 行。チェックはオレンジの薄い丸の中に描く
- `onboarding_allow_alarms`・`onboarding_allow_notifications`・`onboarding_not_now` はそのまま

## 最初の API トークン

- トークンのカードは tint の面 (薄いオレンジ) にし、右上に「この iPhone に保存済み」(または「今のうちに控えてください」) をチェック付きで置く。コピーボタンはカプセルの薄いオレンジ
- curl のコードブロックは inset の面、右下にコピーボタン。下に発火時刻の注記
- 送信後 (`OnboardingTokenSent`): トークンのカード・curl・発火時刻の注記は送る前のまま残し、その下にカウントダウンを tint のカードの中央に 72pt の等幅で足す。`onboarding_usage_example_time` はそのまま
- 主ボタンの切り替え (送る / アラームを許可 / 設定でアラームを許可 / 通知を許可 / 設定で通知を許可 / あとで発行する / ホームへ) は今の条件のまま。アートボードは「送る」の状態を描いた
- 発行の準備中 (ProgressView)・失敗のカード (`onboarding_token_error`・`onboarding_token_retry`) はアートボードに描いていない。失敗のカードは panel の面に danger の文字と副ボタンを置く
