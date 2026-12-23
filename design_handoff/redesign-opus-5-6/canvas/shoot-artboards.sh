#!/usr/bin/env bash
# canvas/project/*.dc.html を 2x で撮影して ../png/ に保存する (冪等: 同名 PNG を上書き)。引数でファイル名の一部を渡すと、一致するものだけを撮る。
# 撮影の前に、中身がアートボードの高さ・幅からはみ出していないかと、下に余っている高さを実測して出力する。
# 4 つのブラウザで分担する。はみ出し・撮影の失敗が 1 つでもあれば exit 1 で終わる
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PNG="$HERE/../png"
BASE="$(basename "$(git -C "$HERE" rev-parse --show-toplevel)")"
# 4 つで 29 枚が 1 分以内に終わり、ほかの作業のブラウザを圧迫しない数
WORKERS=4
mkdir -p "$PNG"
MEASURE='(() => { const r = document.querySelector("[data-root]"); const last = r.lastElementChild.getBoundingClientRect(); const wide = [...r.querySelectorAll("button,a,h1,h2,p,span,div")].filter(e => !e.closest("[style*=\"white-space: pre;\"]") && e.getBoundingClientRect().right > 391).length; const clipped = [...r.querySelectorAll("div,span,h1,button,a")].filter(e => !e.querySelector("svg[viewBox=\"0 0 200 200\"]") && e.scrollWidth > e.clientWidth + 1 && e.clientWidth > 0 && getComputedStyle(e).display !== "inline" && getComputedStyle(e).textOverflow !== "ellipsis" && !e.closest("[style*=\"white-space: pre;\"]")).length; const over = Math.round(last.bottom - r.clientHeight); return `${over > 0 || wide > 0 || clipped > 0 ? "NG" : "OK"} spare=${-over} wide=${wide} clipped=${clipped}`; })()'

# 撮るアートボードの「ファイル名 高さ」を 1 行ずつ持つ。canvas.json が読めない時と、引数に一致するものが無い時は何も撮らずに失敗で終わる
TARGETS="$(jq -r --arg name "${1:-}" '.boards | to_entries[] | select(.key | contains($name)) | "\(.key) \(.value.h)"' "$HERE/project/canvas.json")" || exit 1
[ -n "$TARGETS" ] || { echo "NG no artboard matches: ${1:-}"; exit 1; }

# $1 番目の担当として、割り当て分を検査・撮影する。1 つでも失敗すれば 1 を返す
shoot() {
  local worker="$1" session="$BASE-shoot$1" failed=0 file height result
  while read -r file height; do
    agent-browser --session "$session" set viewport 390 "$height" 2 > /dev/null < /dev/null || failed=1
    if ! agent-browser --session "$session" open "file://$HERE/project/$file" > /dev/null < /dev/null; then
      echo "NG $file open failed"; failed=1; continue
    fi
    # Web フォントの読み込みと描画を待つ。400ms で、目視した画面の数字に Barlow Condensed が当たっていた
    agent-browser --session "$session" wait 400 > /dev/null < /dev/null
    result="$(agent-browser --session "$session" eval "$MEASURE" < /dev/null)"
    echo "$file $result"
    case "$result" in *OK*) ;; *) failed=1 ;; esac
    agent-browser --session "$session" screenshot "$PNG/${file%.dc.html}.png" > /dev/null < /dev/null || { echo "NG $file screenshot failed"; failed=1; }
  done < <(awk -v n="$WORKERS" -v w="$worker" 'NR % n == w' <<< "$TARGETS")
  agent-browser --session "$session" close > /dev/null < /dev/null
  return "$failed"
}

pids=()
for ((i = 0; i < WORKERS; i++)); do shoot "$i" & pids+=("$!"); done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
exit "$failed"
