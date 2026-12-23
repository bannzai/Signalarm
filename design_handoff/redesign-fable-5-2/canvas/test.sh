#!/usr/bin/env bash
# build.mjs と measure-and-shoot.sh のテスト。2 つを tmp/ の下へ写し、agent-browser を偽物に差し替えて実行するので、
# canvas/ と png/ の生成物は書き換えない。前の回の生成物を数えないよう、実行ごとに新しい写し先を作る
# (前の回の写し先は tmp/ に残る)。失敗が 1 つでもあれば exit 1 で終わる
set -u
CANVAS="$(cd "$(dirname "$0")" && pwd)"
# tmp/ は git 管理外で、clone した直後には無い
TMP_ROOT="$(git -C "$CANVAS" rev-parse --show-toplevel)/tmp"
mkdir -p "$TMP_ROOT"
WORK="$(mktemp -d "$TMP_ROOT/redesign-fable-5-2-test.XXXXXX")" || exit 1
COPY="$WORK/handoff/canvas"
mkdir -p "$COPY" "$WORK/bin" "$WORK/failing-node"
cp "$CANVAS/build.mjs" "$CANVAS/measure-and-shoot.sh" "$COPY/"
failures=0

# check <ケースの名前> <期待する値> <実際の値>: 2 つの値が同じなら PASS、違えば FAIL を 1 行出して failures を 1 増やす
check() {
  if [ "$2" = "$3" ]; then
    echo "PASS $1"
  else
    echo "FAIL $1: expected=$2 actual=$3"
    failures=$((failures + 1))
  fi
}

# board_height <アートボードのファイル名>: 写し先の canvas.json にある、そのアートボードの高さ (px) を出す
board_height() {
  jq -r --arg board "$1" '.boards[$board].h' "$COPY/canvas.json"
}

# 偽物の agent-browser。FAKE_FAIL に書いたサブコマンド (set / open / eval / screenshot) だけを失敗させる。
# FAKE_FAIL=set-on-shoot の時は、set.log に 20 行 (計測の 20 枚の分) が溜まった後の set だけを失敗させる。
# set は引数を、自分の 1 つ上のディレクトリの set.log に残す。eval は中身の高さとして、直前に開いたのが
# HomeDark.dc.html なら 1500、ほかは 1234 を返す (どちらも下限の 844 より大きい任意の値で、
# アートボードごとの対応の取り違えを見分けるために 2 つにしている)。screenshot は渡されたパスに空のファイルを作る
cat > "$WORK/bin/agent-browser" <<'FAKE'
#!/usr/bin/env bash
STATE="$(cd "$(dirname "$0")/.." && pwd)"
case "$1" in
  set)
    [ "${FAKE_FAIL:-}" = set ] && exit 1
    [ "${FAKE_FAIL:-}" = set-on-shoot ] && [ "$(wc -l < "$STATE/set.log")" -ge 20 ] && exit 1
    echo "$*" >> "$STATE/set.log" ;;
  open) [ "${FAKE_FAIL:-}" = open ] && exit 1; echo "$2" > "$STATE/opened" ;;
  eval)
    [ "${FAKE_FAIL:-}" = eval ] && exit 0
    case "$(cat "$STATE/opened")" in
      */HomeDark.dc.html) echo 1500 ;;
      *) echo 1234 ;;
    esac ;;
  screenshot) [ "${FAKE_FAIL:-}" = screenshot ] && exit 1; : > "$2" ;;
esac
exit 0
FAKE
chmod +x "$WORK/bin/agent-browser"

# 偽物の node。build.mjs が失敗した時の扱いを確かめるのに使う。FAKE_NODE_OK_CALLS 回までは REAL_NODE (本物の node) に渡し、
# その後の呼び出しを失敗させる。呼んだ回数は、自分の 1 つ上のディレクトリの node-calls に 1 行ずつ残す
cat > "$WORK/failing-node/node" <<'FAKE'
#!/usr/bin/env bash
STATE="$(cd "$(dirname "$0")/.." && pwd)"
echo call >> "$STATE/node-calls"
[ "$(wc -l < "$STATE/node-calls")" -gt "$FAKE_NODE_OK_CALLS" ] && exit 1
exec "$REAL_NODE" "$@"
FAKE
chmod +x "$WORK/failing-node/node"

# build.mjs: heights.json が無い時は全部が下限の高さになり、ダークのコンセプトだけが Main.dc.html になる
node "$COPY/build.mjs" > /dev/null
check "heights.json が無い時のアートボードの数" 20 "$(wc -l < "$COPY/files.txt" | tr -d ' ')"
check "heights.json が無い時の高さ" 844 "$(board_height HomeDark.dc.html)"
check "ダークのコンセプトは Main.dc.html" 1 "$(grep -c '^Main\.dc\.html$' "$COPY/files.txt")"
check "ライトのコンセプトは OnboardingConceptLight.dc.html" 1 "$(grep -c '^OnboardingConceptLight\.dc\.html$' "$COPY/files.txt")"
check "OnboardingConceptDark.dc.html は作らない" 0 "$(grep -c '^OnboardingConceptDark\.dc\.html$' "$COPY/files.txt")"
check "コンセプト以外のダークは <名前>Dark.dc.html" 1 "$(grep -c '^HomeDark\.dc\.html$' "$COPY/files.txt")"

# build.mjs: 実測値が下限より小さい・等しい・大きい時と、実測値が無いアートボード
echo '{"HomeDark.dc.html": 843, "HomeLight.dc.html": 844, "TokensDark.dc.html": 845}' > "$COPY/heights.json"
node "$COPY/build.mjs" > /dev/null
check "実測値が下限より小さい時は下限" 844 "$(board_height HomeDark.dc.html)"
check "実測値が下限と等しい時" 844 "$(board_height HomeLight.dc.html)"
check "実測値が下限より大きい時は実測値" 845 "$(board_height TokensDark.dc.html)"
check "実測値が無いアートボードは下限" 844 "$(board_height TokensLight.dc.html)"
check "アートボードの HTML の高さも実測値" 1 "$(grep -c 'height: 845px' "$COPY/TokensDark.dc.html")"

# measure-and-shoot.sh: 全部が成功する時は exit 0 で、測った高さが heights.json と canvas.json に入り、PNG が 20 枚できる
PATH="$WORK/bin:$PATH" bash "$COPY/measure-and-shoot.sh" > /dev/null
check "成功する時の exit code" 0 "$?"
check "測った高さが canvas.json に入る" 1234 "$(board_height SettingsLight.dc.html)"
check "測った高さが、測ったアートボードの canvas.json に入る" 1500 "$(board_height HomeDark.dc.html)"
check "測った高さが heights.json に入る" 1234 "$(jq -r '."Main.dc.html"' "$COPY/heights.json")"
check "PNG の数" 20 "$(find "$COPY/../png" -name '*.png' | wc -l | tr -d ' ')"
check "PNG の名前はアートボードの名前" 1 "$(find "$COPY/../png" -name 'HomeDark.png' | wc -l | tr -d ' ')"
check "測る時は下限の高さの画面 (20 枚)" 20 "$(grep -c '^set viewport 390 844 2$' "$WORK/set.log")"
check "撮る時は測った高さの画面 (HomeDark の 1 枚)" 1 "$(grep -c '^set viewport 390 1500 2$' "$WORK/set.log")"
check "撮る時は測った高さの画面 (ほかの 19 枚)" 19 "$(grep -c '^set viewport 390 1234 2$' "$WORK/set.log")"

# build.mjs の配置: 横は幅 390 + 間隔 80 ずつ、下の段は上の段の一番高いアートボード (1234) + 段の間 420、段の題の幅は段の端から端まで
check "1 段目の 2 枚目の x" 470 "$(jq -r '.boards["OnboardingAlarmsDark.dc.html"].x' "$COPY/canvas.json")"
check "1 段目の y" 0 "$(jq -r '.boards["Main.dc.html"].y' "$COPY/canvas.json")"
check "2 段目の y" 1654 "$(jq -r '.boards["HomeDark.dc.html"].y' "$COPY/canvas.json")"
check "ライトのアートボードのページ" light "$(jq -r '.boards["HomeLight.dc.html"].page' "$COPY/canvas.json")"
check "1 段目の題の幅 (4 枚)" 1800 "$(jq -r '.notes["onboarding-dark"].maxW' "$COPY/canvas.json")"
check "2 段目の題の幅 (6 枚)" 2740 "$(jq -r '.notes["app-dark"].maxW' "$COPY/canvas.json")"
check "2 段目の題の y" 1354 "$(jq -r '.notes["app-light"].y' "$COPY/canvas.json")"

# build.mjs の部品の分岐: 副ボタンの枠の色、紙片の折り返し、プランの選択、行のリンクとボタン、進捗の点
check "破壊的な副ボタン (Revoke) の枠は文字と同じ赤" 1 "$(grep -c 'border: 1.5px solid #FF6961' "$COPY/TokensDark.dc.html")"
check "本文の色の副ボタンの枠は弱い罫線の色" 0 "$(grep -c 'border: 1.5px solid #F5F5F2;' "$COPY/TokensDark.dc.html")"
check "トークンの紙片は折り返す" 1 "$(grep -c 'white-space: pre-wrap' "$COPY/TokensDark.dc.html")"
check "レシピのスニペットは折り返さない" 0 "$(grep -c 'white-space: pre-wrap' "$COPY/RecipeDetailDark.dc.html")"
check "選択中のプランは 1 つ" 1 "$(grep -o 'aria-pressed="true"' "$COPY/PaywallDark.dc.html" | wc -l | tr -d ' ')"
check "ホームの API tokens の行は API トークンの画面へのリンク" 1 "$(grep -c '<a href="TokensDark.dc.html"' "$COPY/HomeDark.dc.html")"
check "ライトのホームの行はライトの画面へのリンク" 1 "$(grep -c '<a href="TokensLight.dc.html"' "$COPY/HomeLight.dc.html")"
check "最初の画面の進捗の長い点は 1 つ" 1 "$(grep -o 'width: 24px; height: 8px' "$COPY/Main.dc.html" | wc -l | tr -d ' ')"
check "最後の画面の進捗は 4 つとも塗り" 0 "$(grep -o 'height: 8px; border-radius: 4px; background: rgba' "$COPY/OnboardingTokenDark.dc.html" | wc -l | tr -d ' ')"
check "最初の画面の進捗の塗りでない点は 3 つ" 3 "$(grep -o 'height: 8px; border-radius: 4px; background: rgba' "$COPY/Main.dc.html" | wc -l | tr -d ' ')"

# build.mjs: レシピのスニペットの {{ は、カンバスが値の差し込みの記法として読まない形に置き換える
check "スニペットに {{ secrets が残らない" 0 "$(grep -c '{{ secrets' "$COPY/RecipeDetailDark.dc.html")"
check "スニペットの {{ を置き換えた数" 3 "$(grep -o '{&#123;' "$COPY/RecipeDetailDark.dc.html" | wc -l | tr -d ' ')"

# measure-and-shoot.sh: 画面の大きさを変えられない・開けない・測れない・撮れない時はどれも exit 1
for subcommand in set open eval screenshot; do
  PATH="$WORK/bin:$PATH" FAKE_FAIL="$subcommand" bash "$COPY/measure-and-shoot.sh" > /dev/null
  check "agent-browser $subcommand が失敗する時の exit code" 1 "$?"
done

# measure-and-shoot.sh: 計測は通り、撮影の段でだけ画面の大きさを変えられない時も exit 1
: > "$WORK/set.log"
PATH="$WORK/bin:$PATH" FAKE_FAIL=set-on-shoot bash "$COPY/measure-and-shoot.sh" > /dev/null
check "撮影の段だけ set が失敗する時の exit code" 1 "$?"

# measure-and-shoot.sh: build.mjs が 1 回目 (計測の前) で失敗する時と、2 回目 (計測の後の作り直し) で失敗する時は exit 1
for ok_calls in 0 1; do
  : > "$WORK/node-calls"
  REAL_NODE="$(command -v node)" FAKE_NODE_OK_CALLS="$ok_calls" PATH="$WORK/failing-node:$WORK/bin:$PATH" bash "$COPY/measure-and-shoot.sh" > /dev/null
  check "build.mjs が $((ok_calls + 1)) 回目で失敗する時の exit code" 1 "$?"
  check "build.mjs が $((ok_calls + 1)) 回目で失敗する時に呼ばれた回数" "$((ok_calls + 1))" "$(wc -l < "$WORK/node-calls" | tr -d ' ')"
done

echo "failures=$failures"
[ "$failures" -eq 0 ]
