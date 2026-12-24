# API トークン

今の実装: `Alarmify/APIToken/APITokenView.swift`。出す情報 (名前・prefix・作成日・最後に使った日時・静かな時間・トークンのコピー・curl の例・いつ鳴るかの注記・レシピへの札・新しいトークンの発行) と操作は変えない。

アートボード: `TokensDark` / `TokensLight`

## 構成 (上から)

1. 頭: 戻るボタンと題「API tokens」(幅広の太字 30)
2. 「Tokens」のラベル
3. トークン 1 件。カードにせず、下の `hairlineStrong` の罫線で次の 1 件と区切る
   - 名前 (`api_token_name_\(token.id)`。幅広の太字 20)・prefix (等幅。`api_token_\(token.id)` は今と同じく prefix に付ける。1 件を囲む要素に付けると中のボタンの識別子を上書きするため)・作成日・最後に使った日時 (`api_token_last_used_\(token.id)`)、右に「Revoke」(`api_token_revoke_\(token.id)`。`destructive` の枠の丸ボタン)
   - 静かな時間の行 (`api_token_quiet_hours_\(token.id)`): 上下を罫線で挟んだ高さ 44 の行
   - 「Copy token」(`api_token_copy_\(token.id)`): 枠の丸ボタン
   - curl のコードの紙片と、いつ鳴るかの注記 (`curl_example_fire_time`)
   - 「Recipes」と、レシピの名前の札 (`api_token_recipe_\(recipe.rawValue)`)
4. 発行: 名前の入力欄 (`api_token_name`。下線だけ)、「Issue a token」(`api_token_issue`。枠の丸ボタン)、無料プランの注記

## 今からの見た目の差

- トークンのカードをやめ、1 件を罫線で区切った。名前を幅広の太字にして、複数のトークンを名前で見分けやすくした
- 入力欄を角丸の箱から下線だけにした
- レシピの札 (今も枠だけ) をカプセルから角丸 4 の四角にした
- コードの「Copy」を下段の行から右上に移した

## accessibilityIdentifier の対応

要素を消す・統合する変更は無い。

## 描いていない状態

- 発行直後のトークン (`api_token_secret`・`api_token_copy`・`api_token_dismiss_issued`): オンボーディング 4 と同じ形 (橙の線の下に平文のトークンと「Copy」) を一覧の上に出す
- トークンが無い時 (`api_token_empty`)・エラー (`api_token_error`)・プレースホルダーの注記 (`curl_example_placeholder_note`): 今の文言のまま、`paperTertiary` (エラーは `destructive`) の文字で出す
- 失効の確認 (`api_token_revoke_confirm`・`api_token_revoke_delete_alarms`・`api_token_revoke_keep_alarms`): システムの確認ダイアログのまま
- 残ったアラームの取り消しのやり直し (`api_token_retry_cancel_alarms`): 確認ダイアログの中ではなく、今と同じく画面の中に文字ボタンで出す (取り消しが終わっていないトークンがある時だけ)
- 静かな時間の編集 (`quiet_hours_toggle`・`quiet_hours_start`・`quiet_hours_end`・`quiet_hours_time_zone`・`quiet_hours_save`・`quiet_hours_same_time`・`quiet_hours_error`): 今と同じく押し込んで進む画面 (頭は戻るボタンと題) にし、地を `night`、設定と同じ罫線の行に標準の `Toggle`・`DatePicker`・`Picker` を置く。保存は主ボタン
