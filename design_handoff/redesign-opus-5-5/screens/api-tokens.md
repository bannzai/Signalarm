# API トークン

アートボード: `TokensDark`・`TokensLight` (発行した直後でトークンが 1 つある状態)。並びと動きは今の `Alarmify/APIToken/APITokenView.swift` のまま。

- 発行したカード: tint の面。右上に保存済みの注記、トークンは等幅 14pt。下に主ボタン「トークンをコピー」(`api_token_copy`) とカプセルの副ボタン「完了」(`api_token_dismiss_issued`) を横に並べる
- トークンのカード: 名前 17pt semibold と接頭辞を左、右上に danger の縁 (danger の 40%) だけのカプセル「失効する」(`api_token_revoke_<id>`)。その下に発行日と最後に使われた日時 (月・日・時・分。使われていなければ「まだ使われていません」) を 1 行に並べる
- 発行したカードを閉じた後は、今のアプリと同じく鳴らさない時間帯の行の下・curl の上に、カプセルの副ボタン「トークンをコピー」(`api_token_copy_<id>`、高さ 36、コピーのアイコン) を左寄せで出す。発行した直後は上のカードに同じボタンがあるため出さず、アートボードもこの状態を描いた
- カードの中を区切り線で 4 段に分ける: 名前と日付 / 鳴らさない時間帯の行 (`api_token_quiet_hours_<id>`、月のアイコンの台) / curl のコードブロックと発火時刻の注記 / レシピのチップ (`api_token_recipe_<rawValue>`)
- 名前の入力欄 (`api_token_name`) は panel の面・角丸 16・縁 hair2、発行ボタン (`api_token_issue`) はカプセルの副ボタン
- トークンが無い時 (`api_token_empty`、「トークンはまだありません」) は、トークンの見出しの下に panel のカードで文を fg3 で置く。アートボードには描いていない
- 無料プランの注記・エラー・残ったアラームの取り消しのやり直しは今の位置のまま
- 失効の確認 (confirmationDialog・alert) と鳴らさない時間帯の画面 (`QuietHoursView`) はシステムの部品のままで、色だけ accent に合わせる。アートボードには描いていない
