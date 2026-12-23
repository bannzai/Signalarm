# 連携レシピ (一覧と詳細)

今の実装: `Alarmify/Recipes/RecipesView.swift` と `Alarmify/Recipes/IntegrationRecipe.swift`。レシピの種類・要約・手順・スニペット・進む先は変えない。

アートボード: `RecipesDark` / `RecipesLight` (一覧)、`RecipeDetailDark` / `RecipeDetailLight` (GitHub Actions の詳細)

## 一覧の構成

1. 頭: 戻るボタンと題「Integration recipes」
2. 説明文 (エンドポイントだけ等幅)。下に `hairlineStrong` の罫線
3. レシピ 1 件 1 行 (`recipe_\(recipe.rawValue)`): 名前 (17 の半太字) と要約 (13)、右に矢印
4. 「Reference」: 「API reference」の行 (`recipes_api_reference`)

## 詳細の構成

1. 頭: 戻るボタン、右に Web で開くボタン (`recipe_open_web`)、題 (レシピの名前)
2. 「Steps」: 手順 1 件 1 行。左に幅広の太字 20 の数字 (`signalText`)、右に手順の文
3. スニペット: 等幅の見出し (ファイル名・設定項目名。大文字にしない) と、コードの紙片。コードは折り返さず、横にはみ出す分は紙片の中で横にスクロールする

## 今からの見た目の差

- 一覧のカードをやめ、罫線で区切った行にした
- 手順の番号を等幅の小さな数字 (`.footnote`) から、幅広の太い数字 (20) にした
- コードの「Copy」を下段の行から右上に移し、角丸を 10 から 6 にした

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。

## 描いていない状態

- トークンが無い時の説明文 (「Issue an API token to see these snippets with your token filled in.」) とプレースホルダーのスニペット: 同じ形のまま文言だけ今のとおりに変わる
- GitHub Actions 以外のレシピの詳細: 同じ構成 (手順の行 + スニペット)
