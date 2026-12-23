#!/usr/bin/env bash
# build.mjs と shoot-artboards.sh のテスト。redesign-opus-5-5 の写しを ./tmp の下に作ってその中で実行するため、
# リポジトリの生成物は変えない。agent-browser は PATH の先頭に置いた偽物に差し替え、FAKE_AB_FAIL で失敗させる操作を選ぶ。
# 実行: bash design_handoff/redesign-opus-5-5/canvas/test/run-tests.sh (全件が通れば exit 0)
set -u
SRC="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(cd "$SRC/../.." && pwd)/tmp/redesign-opus-5-5-test"
LOG="$WORK/repo/tmp/shoot-redesign-opus-5-5.log"
pass=0
fail=0

# 実際の値が期待の値と同じなら pass、違えば fail を数えて名前と値を出す
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: 期待 [$3] 実際 [$2]"; fi
}
# ファイルに文字列が含まれるかを yes / no で返す
has() { if grep -qF -- "$2" "$1"; then echo yes; else echo no; fi; }

# 写しを作り直し、C に写しの canvas のパスを入れる。前のテストの生成物の影響を受けないようにする
fresh() {
  mkdir -p "$WORK/repo/design_handoff"
  rsync -a --delete "$SRC/" "$WORK/repo/design_handoff/redesign-opus-5-5/"
  C="$WORK/repo/design_handoff/redesign-opus-5-5/canvas"
}

mkdir -p "$WORK/bin"
cat > "$WORK/bin/agent-browser" <<'FAKE'
#!/usr/bin/env bash
# 偽の agent-browser。引数は --session <名前> <操作> ...。FAKE_AB_FAIL に並べた操作だけ失敗する (eval は空の出力で失敗を表す)
op="$3"
case " ${FAKE_AB_FAIL:-} " in
  *" $op "*) [ "$op" = eval ] && exit 0; exit 1 ;;
esac
case "$op" in
  eval) echo 900 ;;
  screenshot) : > "$4" ;;
esac
exit 0
FAKE
chmod +x "$WORK/bin/agent-browser"
export PATH="$WORK/bin:$PATH"

# build.mjs: heights.json が無い時は最小の高さ 844px、キーがある時はその高さに固定する
fresh
mv "$C/heights.json" "$WORK/heights.unused"
node "$C/build.mjs" > /dev/null
check "heights.json が無い時の高さ" "$(has "$C/HomeDark.dc.html" 'min-height: 844px')" yes
printf '{ "HomeDark.dc.html": 1234 }\n' > "$C/heights.json"
node "$C/build.mjs" > /dev/null
check "キーがある時の高さ" "$(has "$C/HomeDark.dc.html" 'height: 1234px')" yes
check "キーが無いアートボードの高さ" "$(has "$C/HomeLight.dc.html" 'min-height: 844px')" yes

# build.mjs: tokens.md の色の表を themes から書き、rgba は「fg の N%」、hex はそのまま書く
check "rgba を fg の割合で書く" "$(has "$C/../tokens.md" '| fg2 | `paperSecondary` | fg の 76% |')" yes
check "hex をそのまま書く" "$(has "$C/../tokens.md" '| bg | `night` | #0B0D10 | #F3F1ED |')" yes

# build.mjs: tokens.md に印の行が無い時は失敗する
fresh
grep -vF -- '<!-- colors:' "$C/../tokens.md" > "$WORK/tokens.nomarker"
mv "$WORK/tokens.nomarker" "$C/../tokens.md"
node "$C/build.mjs" > /dev/null 2> "$WORK/build.err"
check "印の無い tokens.md の exit" "$?" 1
check "印の無い tokens.md の理由" "$(has "$WORK/build.err" 'に <!-- colors:begin --> と <!-- colors:end --> の行が無い')" yes

# shoot-artboards.sh: すべて成功すれば exit 0 で、全アートボードを撮影し、測った高さを heights.json に書く
fresh
bash "$C/shoot-artboards.sh" > "$WORK/shoot.out"
check "成功の exit" "$?" 0
check "成功の件数" "$(cat "$WORK/shoot.out")" "ok=$(wc -l < "$C/files.txt" | tr -d ' ') failed=0"
check "測った高さ" "$(jq '."HomeDark.dc.html"' "$C/heights.json")" 900

# shoot-artboards.sh: open・高さの測定・撮影のどれかが失敗すれば exit 1 で、ログに失敗を書く
fresh
FAKE_AB_FAIL=open bash "$C/shoot-artboards.sh" > /dev/null
check "open の失敗の exit" "$?" 1
check "open の失敗のログ" "$(has "$LOG" 'HomeDark.dc.html open failed')" yes
fresh
FAKE_AB_FAIL=eval bash "$C/shoot-artboards.sh" > /dev/null
check "高さの測定の失敗の exit" "$?" 1
check "高さの測定の失敗のログ" "$(has "$LOG" 'HomeDark.dc.html measure failed')" yes
fresh
FAKE_AB_FAIL=screenshot bash "$C/shoot-artboards.sh" > /dev/null
check "撮影の失敗の exit" "$?" 1
check "撮影の失敗のログ" "$(has "$LOG" 'HomeDark screenshot failed')" yes

# shoot-artboards.sh: build.mjs が失敗すれば撮影に進まず exit 1 で終わる
fresh
printf 'throw new Error("build failed");\n' > "$C/build.mjs"
bash "$C/shoot-artboards.sh" > /dev/null
check "build.mjs の失敗の exit" "$?" 1
check "build.mjs の失敗で撮影しない" "$(has "$LOG" 'exit=0')" no

echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
