#!/usr/bin/env bash
# build.mjs と measure-and-shoot.sh のテスト。2 つを tmp/ の下へ写し、agent-browser を偽物に差し替えて実行するので、
# canvas/ と png/ の生成物は書き換えない。冪等: 写し先を毎回作り直す。失敗が 1 つでもあれば exit 1 で終わる
set -u
CANVAS="$(cd "$(dirname "$0")" && pwd)"
WORK="$(git -C "$CANVAS" rev-parse --show-toplevel)/tmp/redesign-fable-5-2-test"
COPY="$WORK/handoff/canvas"
mkdir -p "$COPY" "$WORK/bin"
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

# 偽物の agent-browser。FAKE_FAIL に書いたサブコマンド (open / eval / screenshot) だけを失敗させる。
# eval は中身の高さとして FAKE_HEIGHT を返し、screenshot は渡されたパスに空のファイルを作る
cat > "$WORK/bin/agent-browser" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  open) [ "${FAKE_FAIL:-}" = open ] && exit 1 ;;
  eval) [ "${FAKE_FAIL:-}" = eval ] || echo "${FAKE_HEIGHT:-900}" ;;
  screenshot) [ "${FAKE_FAIL:-}" = screenshot ] && exit 1; : > "$2" ;;
esac
exit 0
FAKE
chmod +x "$WORK/bin/agent-browser"

# build.mjs: heights.json が無い時は全部が下限の高さになり、ダークのコンセプトだけが Main.dc.html になる
: > "$COPY/files.txt"
find "$COPY" -name heights.json -exec mv {} "$WORK/heights.json.old" \;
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
PATH="$WORK/bin:$PATH" FAKE_HEIGHT=1234 bash "$COPY/measure-and-shoot.sh" > /dev/null
check "成功する時の exit code" 0 "$?"
check "測った高さが canvas.json に入る" 1234 "$(board_height SettingsLight.dc.html)"
check "測った高さが heights.json に入る" 1234 "$(jq -r '."Main.dc.html"' "$COPY/heights.json")"
check "PNG の数" 20 "$(find "$COPY/../png" -name '*.png' | wc -l | tr -d ' ')"

# measure-and-shoot.sh: 開けない・測れない・撮れない時はどれも exit 1
for subcommand in open eval screenshot; do
  PATH="$WORK/bin:$PATH" FAKE_FAIL="$subcommand" bash "$COPY/measure-and-shoot.sh" > /dev/null
  check "agent-browser $subcommand が失敗する時の exit code" 1 "$?"
done

echo "failures=$failures"
[ "$failures" -eq 0 ]
