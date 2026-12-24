# 再デザイン案「Signal Console」(Opus 5.5、issue #285)

審査に出す前のデザインのやり直しとして、Opus 5.5 が作った全画面の案。カンバス: https://claude.ai/artifact/6R6ib5VUJ7c38D4eEcWWyK (ページ「ダーク」「ライト」に同じ画面を並べている)

## 変えないもの

- 画面に出す情報・操作・文言 (`Alarmify/Localizable.xcstrings` の日本語)・画面の構成と遷移・データの型・API
- 要素の `accessibilityIdentifier`。行をタイル・ボタンに変えた所 (ホームの連携、お問い合わせの種別) も、要素を消したり 1 つにまとめたりしていないため、名前はそのまま使える

## 今のデザインから変えた点

- 枠線 (hairline の縁) をやめ、背景と面の明暗でカードを区切る。目立たせるカードは薄いオレンジの面 (tint) にする
- ボタンをすべてカプセル形にし、カードの角丸を 14 から 20 に広げる
- 時刻・トークン・見出しラベルを等幅で揃え、次に鳴るアラームの時刻を 56pt から 72pt に大きくする
- 行の先頭にアイコンの台を置き、履歴に状態の色の点と縦の線、月の登録数に進捗バーを足す
- 今の「アクセントは橙 1 色・状態の語は fg3 で色で成否を分けない」をやめ、状態の点と権限の「拒否」に色 (accent・info の青・fg4・danger) を使う。info の青はこの案で足す色
- ホームの連携の 2 行を 2 枚のタイルに、ペイウォールの特典を 2×2 のタイルに、お問い合わせの種別を横並びのカプセルに変える

## ファイル

| パス | 中身 |
| --- | --- |
| `tokens.md` | 色・文字・形の値と、今の `DesignTokens.swift` との対応 |
| `screens/*.md` | 画面ごとの仕様 (変えた点と、使う識別子) |
| `png/*.png` | アートボードの 2x の画像 (25 枚: 表紙と 12 画面 × Dark / Light) |
| `canvas/build.mjs` | アートボード (`.dc.html`) と `canvas.json` を生成するスクリプト |
| `canvas/shoot-artboards.sh` | 生成したアートボードの高さを測って固定し、`png/` に撮影するスクリプト |

## 作り直す手順

```bash
node design_handoff/redesign-opus-5-5/canvas/build.mjs
bash design_handoff/redesign-opus-5-5/canvas/shoot-artboards.sh
```

`shoot-artboards.sh` は agent-browser で各アートボードを開いて撮影する。カンバスへの反映は、生成した `canvas/*.dc.html` と `canvas/canvas.json` をカンバスの `project/` に送り直す。

## アートボードに描いていない状態

読み込み中・失敗・空の状態、システムのアラートと確認のダイアログ、鳴らさない時間帯の画面、登録済みのアラームの一覧、すべての履歴の画面は描いていない。描き方は `screens/*.md` に文で書いた。
