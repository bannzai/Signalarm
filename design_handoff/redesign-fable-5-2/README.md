# Signalarm 全画面デザイン案 (Fable 5.2)

https://github.com/bannzai/Signalarm/issues/286 で、審査の前のデザインのやり直しとして Fable 5.2 が作った案。同じ依頼を別のモデルに出した案と見比べて、owner が採る案を選ぶためのもの。アプリのコード (`Alarmify/`) は変えていない。

- デザインカンバス (ダーク / ライトの 2 ページ、各 10 アートボード):
  https://claude.ai/artifact/WazkSXGpLtTAGNLb44uWDZ
- 画面に出す情報・操作・文言・画面の構成 (どの画面があり、どこへ進むか) は今のアプリのまま。変えたのは見た目 (レイアウト・色・文字・余白・部品の形) だけ

## 今のデザインから変えた点

1. カードをやめた。角丸の面 (`CardBackground`) で情報を囲まず、画面の幅いっぱいの罫線と余白で区切る
2. 見出しと数字を幅広の太い書体にした (SF Pro の `Font.Width.expanded`)。時刻は等幅 56pt から幅広 84pt に上げ、ホームの主役にした
3. 橙の塗りを「次に鳴るアラーム」の帯 (とオンボーディングの路線図の終点) に集めた。主ボタンは橙の塗りから文字色の塗り (ダークは白、ライトは黒) に変え、橙はほかに小さな文字・アイコン・細い線と枠の強調 (段階のラベル・手順の数字・最初のトークンの上の線・「Best value」の札など) にだけ使う
4. 地の色を純粋な黒 / 白にし、ボタンを角丸 12 の四角から丸ボタンに、強調のチップ (トークンの prefix・「Best value」) を橙の薄い塗りのカプセルから枠だけの四角い札に変えた
5. 履歴を「時刻の列 + 内容の列」の時刻表の形にし、ペイウォールのプランを縦に積んだ 2 枚から横に並べた 2 枚にして価格を大きくした

## 構成

| パス | 内容 |
| --- | --- |
| `tokens.md` | デザイントークン (色・文字・余白・部品の形) と、今の `DesignTokens.swift` からの対応 |
| `screens/*.md` | 画面ごとの仕様 (構成・今の実装からの見た目の差・`accessibilityIdentifier` の対応・描いていない状態の扱い) |
| `png/*.png` | アートボードの書き出し (幅 390 の 2 倍。高さは画面ごと)。ファイル名はアートボード名と同じ |
| `canvas/build.mjs` | アートボード (`*.dc.html`)・`canvas.json`・`files.txt` の生成元。画面の構成はここが正 |
| `canvas/measure-and-shoot.sh` | アートボードの高さを測って `heights.json` に書き、作り直してから撮影して `png/` を更新する |
| `canvas/test.sh` | `build.mjs` と `measure-and-shoot.sh` のテスト。`tmp/` の下の写しで、偽物の agent-browser を使って実行する (`bash design_handoff/redesign-fable-5-2/canvas/test.sh`) |
| `canvas/*.dc.html`・`canvas/canvas.json`・`canvas/heights.json`・`canvas/files.txt` | 生成済みのアートボードとカンバスの配置 |

## アートボード一覧

| アートボード (ダーク / ライト) | 画面 | 仕様 |
| --- | --- | --- |
| `Main` / `OnboardingConceptLight` | オンボーディング 1: コンセプト | `screens/onboarding.md` |
| `OnboardingAlarmsDark` / `OnboardingAlarmsLight` | オンボーディング 2: アラームの許可 | `screens/onboarding.md` |
| `OnboardingPushDark` / `OnboardingPushLight` | オンボーディング 3: 通知の許可 | `screens/onboarding.md` |
| `OnboardingTokenDark` / `OnboardingTokenLight` | オンボーディング 4: 最初の API トークン | `screens/onboarding.md` |
| `HomeDark` / `HomeLight` | ホーム | `screens/home.md` |
| `TokensDark` / `TokensLight` | API トークン | `screens/api-tokens.md` |
| `RecipesDark` / `RecipesLight` | 連携レシピ (一覧) | `screens/recipes.md` |
| `RecipeDetailDark` / `RecipeDetailLight` | 連携レシピ (GitHub Actions の詳細) | `screens/recipes.md` |
| `SettingsDark` / `SettingsLight` | 設定 | `screens/settings.md` |
| `PaywallDark` / `PaywallLight` | ペイウォール | `screens/paywall.md` |

## カンバスを作り直す

1. `bash design_handoff/redesign-fable-5-2/canvas/measure-and-shoot.sh` でアートボード・`canvas.json`・`png/` を作り直す (アートボードが読む `support.js` はカンバスが配るファイルで、このディレクトリには無い。撮影は `support.js` の無い静的な HTML として開く。冪等。アートボードと `canvas.json` は同じ内容になり、PNG は文字の縁の描画の差で数十〜百画素ほど変わることがある。agent-browser のセッション名は worktree 名)
2. `canvas/canvas.json` と `canvas/files.txt` に載っている `*.dc.html` を、カンバスの `project/` 配下へ同じ名前で送り直す

## 前提

- 見本の値 (時刻・アラームの題・トークンの prefix `alm_9f2c`・価格 $14.99 / $1.99・Account ID) は絵のための作り物で、実在の値ではない。価格は RevenueCat の offering から取れた値だけを表示する今の実装のままにする
- 幅広の書体は、カンバスでは Google Fonts の Archivo (wdth 125) で代えている。実装では SF Pro の幅広を使い、フォントを同梱しない
- アートボードにしていない画面と状態 (登録済みのアラームの一覧・履歴の全件・お問い合わせ・静かな時間の編集・発行直後のトークン・空の状態・エラー・確認のダイアログ) は、`tokens.md` の部品を同じ決まりで当てる。画面ごとの扱いは `screens/*.md` の「描いていない状態」に書いた
- 要素を消す・統合する変更は無い。今の `accessibilityIdentifier` は全て同じ名前のまま付けられる (画面ごとの対応は `screens/*.md`)

## セッション再開

```
cd /Users/bannzai/worktrees/bannzai/Signalarm/issue-286
claude --resume 683001c5-8362-4dc2-b372-2cc4f8aeaf1b
```
