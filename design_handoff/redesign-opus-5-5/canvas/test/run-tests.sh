#!/usr/bin/env bash
# build.mjs と shoot-artboards.sh のテスト。redesign-opus-5-5 の写しを ./tmp の下に作ってその中で実行するため、
# リポジトリの生成物は変えない。agent-browser は PATH の先頭に置いた偽物に差し替え、FAKE_AB_FAIL で失敗させる操作を選ぶ。
# 実行: bash design_handoff/redesign-opus-5-5/canvas/test/run-tests.sh (全件が通れば exit 0)
set -u
SRC="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(cd "$SRC/../.." && pwd)/tmp/redesign-opus-5-5-test"
LOG="$WORK/repo/tmp/shoot-redesign-opus-5-5.log"
# 偽の agent-browser が set viewport の引数を 1 行ずつ書くファイル
VIEWPORTS="$WORK/viewports.txt"
# アートボードの枚数の期待値。表紙 1 枚と、12 画面をダーク・ライトで描いた 24 枚 (issue #285 の完了条件の画面とその前後の画面)
ARTBOARDS=25
pass=0
fail=0

# 実際の値が期待の値と同じなら pass、違えば fail を数えて名前と値を出す
check() {
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: 期待 [$3] 実際 [$2]"; fi
}
# ファイルに文字列が含まれるかを yes / no で返す
has() { if grep -qF -- "$2" "$1"; then echo yes; else echo no; fi; }

# 写しを作り直し、CANVAS_COPY に写しの canvas のパスを入れる。前のテストの生成物の影響を受けないようにする
fresh() {
  mkdir -p "$WORK/repo/design_handoff"
  rsync -a --delete "$SRC/" "$WORK/repo/design_handoff/redesign-opus-5-5/"
  CANVAS_COPY="$WORK/repo/design_handoff/redesign-opus-5-5/canvas"
  : > "$VIEWPORTS"
}

mkdir -p "$WORK/bin"
cat > "$WORK/bin/agent-browser" <<'FAKE'
#!/usr/bin/env bash
# 偽の agent-browser。引数は --session <名前> <操作> ...。FAKE_AB_FAIL に並べた操作だけ失敗する (eval は空の出力で失敗を表す)。
# set viewport と open は直前に設定した倍率で分け、高さを測る回を set:1・open:1、撮影の回を set:2・open:2 と書く。
# set viewport の引数は FAKE_AB_VIEWPORTS のファイルに 1 行ずつ書き、最後の行の倍率をその後の open の回とする
op="$3"
key="$op"
if [ "$op" = set ]; then echo "${*:5}" >> "$FAKE_AB_VIEWPORTS"; key="set:${!#}"; fi
[ "$op" = open ] && key="open:$(tail -1 "$FAKE_AB_VIEWPORTS" | awk '{print $NF}')"
case " ${FAKE_AB_FAIL:-} " in
  *" $key "*) [ "$op" = eval ] && exit 0; exit 1 ;;
esac
case "$op" in
  eval) echo 900 ;;
  screenshot) : > "$4" ;;
esac
exit 0
FAKE
chmod +x "$WORK/bin/agent-browser"
export PATH="$WORK/bin:$PATH"
export FAKE_AB_VIEWPORTS="$VIEWPORTS"

# build.mjs: heights.json が無い時は最小の高さ 844px、キーがある時はその高さに固定し、canvas.json のボードの高さにも書く
fresh
mv "$CANVAS_COPY/heights.json" "$WORK/heights.unused"
# 写し元の生成済みの files.txt と色の表を空にし、build.mjs が書き直したことを下の確認で見る
: > "$CANVAS_COPY/files.txt"
perl -0pi -e 's/(<!-- colors:begin -->\n).*?(<!-- colors:end -->)/$1$2/s' "$CANVAS_COPY/../tokens.md"
node "$CANVAS_COPY/build.mjs" > /dev/null
check "heights.json が無い時の高さ" "$(has "$CANVAS_COPY/HomeDark.dc.html" 'min-height: 844px')" yes
check "heights.json が無い時のボードの高さ" "$(jq '.boards["HomeDark.dc.html"].h' "$CANVAS_COPY/canvas.json")" 844
check "アートボードの枚数" "$(wc -l < "$CANVAS_COPY/files.txt" | tr -d ' ')" "$ARTBOARDS"
check "ボードの枚数" "$(jq '.boards | length' "$CANVAS_COPY/canvas.json")" "$ARTBOARDS"
printf '{ "HomeDark.dc.html": 1234 }\n' > "$CANVAS_COPY/heights.json"
node "$CANVAS_COPY/build.mjs" > /dev/null
check "キーがある時の高さ" "$(has "$CANVAS_COPY/HomeDark.dc.html" 'height: 1234px')" yes
check "キーがある時のボードの高さ" "$(jq '.boards["HomeDark.dc.html"].h' "$CANVAS_COPY/canvas.json")" 1234
check "キーが無いアートボードの高さ" "$(has "$CANVAS_COPY/HomeLight.dc.html" 'min-height: 844px')" yes
check "表紙のボードの大きさ" "$(jq -c '.boards["Main.dc.html"] | [.w, .h]' "$CANVAS_COPY/canvas.json")" "[1120,640]"

# build.mjs: tokens.md の色の表を themes から書く。rgba は fg なら「fg の N%」、ほかの色なら「#RRGGBB の N%」、hex はそのまま
check "rgba を fg の割合で書く" "$(has "$CANVAS_COPY/../tokens.md" '| fg2 | `paperSecondary` | fg の 76% |')" yes
check "rgba をほかの色の割合で書く" "$(has "$CANVAS_COPY/../tokens.md" '| accentSoft | `signalSoft` | #F97316 の 16% | #F97316 の 14% |')" yes
check "hex をそのまま書く" "$(has "$CANVAS_COPY/../tokens.md" '| bg | `night` | #0B0D10 | #F3F1ED |')" yes

# build.mjs: tokens.md の印の行が片方でも無い時は、理由を出して exit 1
for marker in begin end; do
  fresh
  grep -vF -- "<!-- colors:$marker -->" "$CANVAS_COPY/../tokens.md" > "$WORK/tokens.nomarker"
  mv "$WORK/tokens.nomarker" "$CANVAS_COPY/../tokens.md"
  node "$CANVAS_COPY/build.mjs" > /dev/null 2> "$WORK/build.err"
  check "colors:$marker の無い tokens.md の exit" "$?" 1
  check "colors:$marker の無い tokens.md の理由" "$(has "$WORK/build.err" 'に <!-- colors:begin --> と <!-- colors:end --> の行が無い')" yes
done

# build.mjs: rows に並べた画面と screens の画面が食い違う時 (rows にだけある・rows に無い) は、理由を出して exit 1
for edit in 's/Paywall: "ペイウォール" \}/Paywall: "ペイウォール", Extra: "x" }/' 's/, Paywall: "ペイウォール" \}/ }/'; do
  fresh
  perl -pi -e "$edit" "$CANVAS_COPY/build.mjs"
  node "$CANVAS_COPY/build.mjs" > /dev/null 2> "$WORK/build.err"
  check "rows と screens の食い違い ($edit) の exit" "$?" 1
  check "rows と screens の食い違い ($edit) の理由" "$(has "$WORK/build.err" 'と screens の画面')" yes
done

# shoot-artboards.sh: すべて成功すれば exit 0 で全アートボードを撮影し、表紙を除いて測った高さを heights.json に書く。
# 表紙は 1120x640、画面は測った高さで撮る
fresh
bash "$CANVAS_COPY/shoot-artboards.sh" > "$WORK/shoot.out"
check "成功の exit" "$?" 0
check "成功の件数" "$(cat "$WORK/shoot.out")" "ok=$ARTBOARDS failed=0"
check "測った高さ" "$(jq '."HomeDark.dc.html"' "$CANVAS_COPY/heights.json")" 900
check "表紙の高さを測らない" "$(jq 'has("Main.dc.html")' "$CANVAS_COPY/heights.json")" false
check "表紙を撮る大きさ" "$(has "$VIEWPORTS" '1120 640 2')" yes
check "画面を撮る大きさ" "$(has "$VIEWPORTS" '390 900 2')" yes
check "画面の高さを測る大きさ" "$(has "$VIEWPORTS" '390 844 1')" yes

# shoot-artboards.sh: set viewport・open・高さの測定・撮影のどれかが失敗すれば exit 1 で、ログに失敗を書く
for scale in 1 2; do
  fresh
  FAKE_AB_FAIL="set:$scale" bash "$CANVAS_COPY/shoot-artboards.sh" > "$WORK/shoot.out"
  check "${scale}x の set viewport の失敗の exit" "$?" 1
  check "${scale}x の set viewport の失敗の件数" "$(cat "$WORK/shoot.out")" "ok=$ARTBOARDS failed=1"
done
fresh
FAKE_AB_FAIL=open:1 bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "高さを測る回の open の失敗の exit" "$?" 1
check "高さを測る回の open の失敗のログ" "$(has "$LOG" 'HomeDark.dc.html open failed')" yes
check "高さを測る回の open の失敗で撮影の回は撮る" "$(has "$LOG" 'HomeDark exit=0')" yes
fresh
FAKE_AB_FAIL=open:2 bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "撮影の回の open の失敗の exit" "$?" 1
check "撮影の回の open の失敗のログ" "$(has "$LOG" 'HomeDark open failed')" yes
check "撮影の回の open の失敗で高さは測る" "$(jq '."HomeDark.dc.html"' "$CANVAS_COPY/heights.json")" 900
fresh
FAKE_AB_FAIL=eval bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "高さの測定の失敗の exit" "$?" 1
check "高さの測定の失敗のログ" "$(has "$LOG" 'HomeDark.dc.html measure failed')" yes
fresh
FAKE_AB_FAIL=screenshot bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "撮影の失敗の exit" "$?" 1
check "撮影の失敗のログ" "$(has "$LOG" 'HomeDark screenshot failed')" yes

# shoot-artboards.sh: 1 回目の build.mjs だけが失敗すれば、高さを測らず撮影もせず exit 1 で終わる (2 回目は成功する build.mjs にする)
fresh
mv "$CANVAS_COPY/build.mjs" "$CANVAS_COPY/build.real.mjs"
printf 'import { existsSync, writeFileSync } from "node:fs";\nconst mark = new URL("./build.ran", import.meta.url);\nif (!existsSync(mark)) { writeFileSync(mark, ""); throw new Error("first build failed"); }\nawait import("./build.real.mjs");\n' > "$CANVAS_COPY/build.mjs"
bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "1 回目の build.mjs の失敗の exit" "$?" 1
check "1 回目の build.mjs の失敗で撮影しない" "$(has "$LOG" 'exit=0')" no
check "1 回目の build.mjs の失敗で高さを測らない" "$(jq -c . "$CANVAS_COPY/heights.json")" "{}"

# shoot-artboards.sh: 高さを書いた後の 2 回目の build.mjs が失敗すれば、撮影せず exit 1 で終わる
fresh
mv "$CANVAS_COPY/build.mjs" "$CANVAS_COPY/build.real.mjs"
printf 'import { existsSync, writeFileSync } from "node:fs";\nconst mark = new URL("./build.ran", import.meta.url);\nif (existsSync(mark)) throw new Error("second build failed");\nwriteFileSync(mark, "");\nawait import("./build.real.mjs");\n' > "$CANVAS_COPY/build.mjs"
bash "$CANVAS_COPY/shoot-artboards.sh" > /dev/null
check "2 回目の build.mjs の失敗の exit" "$?" 1
check "2 回目の build.mjs の失敗で撮影しない" "$(has "$LOG" 'exit=0')" no
check "2 回目の build.mjs の前に高さを測る" "$(jq '."HomeDark.dc.html"' "$CANVAS_COPY/heights.json")" 900

echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
