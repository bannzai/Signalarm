# ホーム

アートボード: `HomeDark`・`HomeLight`。並び (注意のカード → 次に鳴るアラーム → 登録済みのアラーム → 直近のアラーム → 連携 → エラー) と遷移先は今の `Alarmify/ContentView.swift` のまま。

- 注意のカード (`home_attention_<id>`): 警告のアイコン + 文 + 右にカプセルの副ボタン (`home_attention_action_<id>`)。panel の面に accentSoft の縁
- 次に鳴るアラーム (`home_next_alarm`): tint の面・角丸 28 の大きいカード。時刻を等幅 72pt にし、右に「午前 · 今日」を並べる。タイトルは 19pt semibold、トークンの接頭辞はチップ
- 次のアラームが無い時 (`home_next_alarm_empty`・`home_next_alarm_ring_test`): panel のカードに文と副ボタン。アートボードには描いていない
- 登録済みのアラーム (`home_scheduled_alarms`): 先頭にアイコンの台を置いた 1 行のカード。押した先の一覧は今のまま
- 直近のアラーム: 行の左に状態の点を置き、点を縦の線でつないで時系列に見せる。点の色は状態の種類で変える (鳴った: accent、登録済み・反映待ち: info、取り消し・スキップ・時刻超過: fg4、失敗・配送できず: danger)。今は状態の文の色を変えていないため、点の色が新しい表示になる。状態の文言は今のまま
- Pro の「すべての履歴を見る」(`home_history_all`) と無料の「それより前の履歴は Pro で見られます」(`home_history_upgrade`) は、カードの最後の行に accentText の文字で置く
- 連携: 今の 1 枚のカードの 2 行 (`account_api_tokens`・`open_recipes`) を、横に並ぶ 2 枚のタイルに変える。行を消さずに形だけ変えるため、識別子はそのまま使える。API トークンのタイルに数を出し、連携レシピのタイルには今と同じく数を出さない
- ナビゲーションの設定ボタン (`open_settings`) は歯車のアイコンだけ (今の Label のまま、文字は隠れる)
