# デザイントークン (再デザイン案「Signal Console」、Opus 5.5)

今の `Alarmify/Shared/DesignSystem/DesignTokens.swift` の役割ごとに、この案での値を書く。アクセントのオレンジ (#F97316) は今のまま残し、それ以外の面と文字の色を作り直した。色の表は `canvas/build.mjs` の `themes` から生成する (値を変える時は `themes` を直して `node canvas/build.mjs` を実行する)。

## 色

<!-- colors:begin -->
| この案の名前 | 今のトークン | Dark | Light | 使う場所 |
| --- | --- | --- | --- | --- |
| bg | `night` | #0B0D10 | #F3F1ED | 画面の背景 |
| panel | `panel` | #14171C | #FFFFFF | カード・行・入力欄 |
| inset | `nightInset` | #1B1F26 | #ECE9E3 | コードブロック・アイコンの台・チップ・進捗バーの溝 |
| tint | (新規) | #21170F | #FFF1E6 | 次に鳴るアラーム・発行したトークン・選んだプランなど、目立たせるカードの面 |
| fg | `paper` | #EEF0F3 | #14161A | 主な文字 |
| fg2 | `paperSecondary` | fg の 76% | fg の 74% | リード文・本文 |
| fg3 | `paperTertiary` | fg の 60% | fg の 60% | 注記・セクション見出し・日時 |
| fg4 | `paperQuaternary` | fg の 36% | fg の 36% | シェブロン・時間帯スキップの点 |
| hair | `hairline` | fg の 8% | fg の 8% | カードの中の区切り線 |
| hair2 | `hairlineStrong` | fg の 16% | fg の 16% | 入力欄・副ボタン・選んでいないプランの縁 |
| accent | `signal` | #F97316 | #F97316 | 主ボタン・番号の丸・進捗・選択 |
| accentText | `signalText` | #FF8A3D | #AD3808 | 見出しラベル・戻るボタン・リンク |
| accentSoft | `signalSoft` | #F97316 の 16% | #F97316 の 14% | アイコンの台・コピーボタン・tint のカードの縁 |
| onAccent | `onSignal` | #14161A | #14161A | オレンジの上の文字 (Light も黒にして、白より読みやすくした) |
| info | (新規) | #6AB4FF | #1D6FD1 | 履歴の「この iPhone に登録済み」の点 |
| danger | `destructive` | #FF5A4E | #D92D20 | 失効・アカウント削除・拒否 |
<!-- colors:end -->

`signalLine` (オレンジの 40% の縁) はこの案では使わない。目立たせるカードは tint の面と accentSoft の 1px の縁で表す。

## 文字

アートボードは Web フォントで描いているが、アプリでは次の対応で置き換える。

| アートボード | アプリ |
| --- | --- |
| Inter / Noto Sans JP | SF Pro / ヒラギノ (システムフォント) |
| JetBrains Mono | SF Mono (`.monospaced`) |

| 用途 | 大きさ / 行の高さ / 太さ |
| --- | --- |
| 大見出し (ホームの Signalarm) | 32 / 40 / bold |
| オンボーディング・ペイウォールの見出し | 30 / 40 (ペイウォールは 28 / 38) / bold、字間 -0.02em |
| 次に鳴るアラームの時刻・送信後のカウントダウン | 等幅 72 / 80 / medium、字間 -0.04em (今の `clockDigits` 56 から大きくした) |
| ナビゲーションのタイトル・カードの名前 | 17 / semibold |
| 行の文字 | 16 / 22 |
| リード文 | 15〜16 / 24〜26 |
| 注記 | 13 / 19〜20 |
| 見出しラベル (eyebrow・セクション見出し) | 等幅 11 / 16、字間 0.12em、大文字 |
| チップ・トークンの接頭辞 | 等幅 11〜13 |

セクション見出しは、今の footnote semibold から eyebrow と同じ等幅のラベルに揃えた。

## 形と余白

| 項目 | 今 | この案 |
| --- | --- | --- |
| カードの角丸 | 14 | 20 (次に鳴るアラームは 28) |
| ボタン | 角丸 12 の矩形 | カプセル (角丸 999) |
| 主ボタンの高さ | 52 | 54 |
| 行の最小の高さ | 48 | 52 |
| コードブロックの角丸 | 10 | 14 |
| アイコンの台 | 40×40 (オンボーディングだけ) | 32〜44 の角丸の台を、行の先頭にも置く |
| カードの縁 | hairline 1px | 縁なし。面の明暗 (bg と panel) で区切る |
| 画面の横の余白 | 16 (カード) / 20 (文字) | 16 (カード) / 24 (文字) |
