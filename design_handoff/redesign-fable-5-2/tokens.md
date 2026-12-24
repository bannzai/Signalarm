# デザイントークン (Fable 5.2 の案)

値の正は `canvas/build.mjs` の `THEMES` と各部品の関数。今のトークンは `Alarmify/Shared/DesignSystem/DesignTokens.swift`。名前は今のトークンのまま使い、値だけを変える (足すのは `onSignalSecondary` の 1 つ)。

## 色

| 今のトークン | この案の役割 | ダーク | ライト |
| --- | --- | --- | --- |
| `night` | 地 | `#000000` | `#FFFFFF` |
| `nightInset` | コードの紙片の地 | `#141414` | `#F1F0EC` |
| `panel` | 使わない (カードをやめたため。シートの地は `night`) | - | - |
| `paper` | 文字・主ボタンの塗り | `#F5F5F2` | `#0A0A0B` |
| `paperSecondary` | 本文 | `paper` の 78% | `paper` の 76% |
| `paperTertiary` | 補足・セクションのラベル | `paper` の 60% | `paper` の 62% |
| `paperQuaternary` | 行の右の矢印 | `paper` の 36% | `paper` の 36% |
| `hairline` | 行の間の罫線 | `paper` の 14% | `paper` の 12% |
| `hairlineStrong` | セクションの頭の罫線・副ボタンの枠 | `paper` の 28% | `paper` の 28% |
| `signal` | 次に鳴るアラームの帯の塗り・路線図の終点の塗り・最初のトークンの上の線 | `#F97316` | `#F97316` |
| `signalText` | 橙の文字・アイコン・札の枠 (オンボーディングの段階のラベル・権限の画面のチェック・手順の数字・「Signalarm Pro」・「Best value」の札の文字と枠) | `#F97316` | `#C2410C` |
| `signalSoft`・`signalLine` | 使わない (橙の薄い塗りと枠をやめたため) | - | - |
| `onSignal` | 橙の塗りの上の文字。配色を問わず黒 | `#0A0A0B` | `#0A0A0B` |
| (新設) `onSignalSecondary` | 橙の塗りの上の補足の文字 | `#0A0A0B` の 78% | `#0A0A0B` の 78% |
| `destructive` | 失効・アカウントの削除 | `#FF6961` | `#D70015` |

コントラスト比 (WCAG 2 の相対輝度の式で計算した値。4.5:1 以上が本文の基準): 橙 `#F97316` の上の黒 `#0A0A0B` は 7.06:1、その補足の文字 (78%) は 5.22:1、ライトの白地の `#C2410C` は 5.18:1、ダークの黒地の `#F97316` は 7.49:1、ライトの白地の `#D70015` は 5.38:1、ダークの黒地の `#FF6961` は 7.45:1、`paperTertiary` はダークで 6.82:1・ライトで 5.65:1 (コードの紙片の地の上で 5.42:1)。`hairlineStrong` の枠は地に対して約 2:1 で、枠だけでは 3:1 に届かないため、枠のある部品 (副ボタン・入力欄・プラン) は必ず文字のラベルを伴わせ、選択中のプランは `paper` の太い枠と塗りの丸で示す。

## 文字

| 役割 | 実装 | カンバスでの大きさ |
| --- | --- | --- |
| 次に鳴る時刻 | `.system(size: 84, weight: .heavy).width(.expanded)`、`monospacedDigit()` | 84 |
| オンボーディングの見出し | `.largeTitle.weight(.heavy).width(.expanded)` | 36 |
| 画面の題 (押し込んで進んだ画面・ペイウォール) | `.title.weight(.heavy).width(.expanded)` | 30 |
| ホームの題・手順の数字 | `.title3.weight(.heavy).width(.expanded)` | 20〜22 |
| トークンの名前・時刻の「AM」 | `.title3.weight(.bold).width(.expanded)` | 20 |
| プランの価格 | `.title2.weight(.heavy).width(.expanded)`、`monospacedDigit()` | 26 |
| 権限の画面の一覧の題 | `.subheadline.weight(.bold).width(.expanded)` | 15 |
| プランの名前 | `.footnote.weight(.bold).width(.expanded)` | 13 |
| 履歴の時刻 | `.subheadline.weight(.bold).width(.expanded)`、`monospacedDigit()` | 15 |
| セクションのラベル (大文字) | `.caption2.weight(.bold).width(.expanded)`、字間 0.08em、`textCase(.uppercase)` | 11 |
| 行の文字・ボタン | `.body` (ボタンは `.semibold`) | 17。副ボタンは 16、コードの紙片の「Copy」は 14 |
| 本文 | `.callout` / `.subheadline` | 15〜16 |
| 補足 | `.footnote` | 13 |
| トークン・コード | `.system(.footnote, design: .monospaced)` | 12〜15 (prefix は 12) |

時刻だけは今と同じく固定の大きさで、ほかは Dynamic Type の text style に乗せる。

## 余白と形

| 今のトークン | この案の値 | 補足 |
| --- | --- | --- |
| `screenHorizontalPadding`・`textHorizontalPadding`・`rowHorizontalPadding` | 20 | 行もラベルも左右 20 にそろえ、罫線は画面の端まで引く |
| `heroHorizontalPadding` | 24 | オンボーディングとペイウォール。オンボーディングの下端のボタンの並びだけ左右 20 |
| `cardCornerRadius`・`featureCardCornerRadius` | 使わない | カードをやめたため |
| `buttonCornerRadius`・`smallButtonCornerRadius` | 高さの半分 (丸ボタン) | `Capsule()` |
| `codeBlockCornerRadius` | 6 | コードの紙片 |
| `primaryButtonHeight` | 56 | |
| `secondaryButtonHeight` | 52 | 「Issue a token」。トークンの行の「Copy token」と「Revoke」は 44、オンボーディングのトークンの下の「Copy」は 36 |
| `textButtonHeight` | 44 | |
| `chipHeight` | 28 | 見た目の高さ。押せる札は 44 の領域を取る。橙の帯の中の prefix の札だけ 24 |
| `rowMinHeight` | 56 | |
| `hairlineWidth` | 1 | 副ボタンの枠・選択中のプランの枠は 1.5〜2 |

## 部品

| 今の部品 (`DesignComponents.swift`) | この案の形 |
| --- | --- |
| `PrimaryButtonStyle` | `paper` の塗り・`night` の文字の丸ボタン。1 画面に 1 つ |
| `SecondaryButtonStyle` | 枠 1.5 の丸ボタン。塗り無し |
| `DestructiveOutlineButtonStyle` | 枠と文字が `destructive` の丸ボタン |
| `CardBackground` | 使わない。まとまりは上の `hairlineStrong` の罫線と余白で示す |
| `SectionHeader` | 幅広の大文字のラベル + 下に `hairlineStrong` の罫線 |
| `ListRow` | 高さ 56、下に `hairline` の罫線、画面の幅いっぱい |
| `Chip` | 枠 1・角丸 4 の札 (橙の帯の中の prefix の札だけ枠 1.5)。塗り無し。強調 (`filled`) は枠と文字を `signalText` にするだけで、`signalSoft` の地を使わない |
| `CodeBlock` | `nightInset` の地・角丸 6。「Copy」は右上 (今は下段の行) |
| `ProgressSegments` | 4 つの点。今いる画面だけ横に長い (幅 24)。済んだ画面と今の画面は `paper`、残りは `hairlineStrong` |

## アイコン

カンバスの線画は絵のための代わりで、実装では今の SF Symbols をそのまま使う (名前を変えない)。
