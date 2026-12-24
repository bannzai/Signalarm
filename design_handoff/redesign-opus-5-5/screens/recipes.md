# 連携レシピ

アートボード: `RecipesDark`・`RecipesLight` (一覧)、`RecipeDetailDark`・`RecipeDetailLight` (GitHub Actions の詳細)。文言と遷移は今の `Alarmify/Recipes/RecipesView.swift` のまま。

## 一覧

- リード文の `POST /v1/alarms` は、accentSoft の面の等幅の札にする
- 6 つのレシピの行 (`recipe_<rawValue>`) の先頭に、2 文字の等幅の略号 (sh・GH・HA・SC・GF・UK) を入れた 40pt の台を置く。略号は新しい装飾で、アプリでは文言のキーにせず `IntegrationRecipe` の rawValue ごとの固定の記号として持つ
- API リファレンス (`recipes_api_reference`) の行は、シェブロンの代わりに外部リンクのアイコンを置く (Web を開く行のため)

## 詳細

- 手順の番号を、オレンジの塗りの丸に等幅の数字を入れた形に変える
- スニペットのラベルは等幅 12pt、コードブロックは inset の面・角丸 14、右下にコピーボタン (`recipe_copy_<rawValue>_<index>`)。どのブロックも今と同じく折り返さず、横にスクロールする
- 右上の「Web でこのレシピを見る」(`recipe_open_web`) はアイコンだけ
