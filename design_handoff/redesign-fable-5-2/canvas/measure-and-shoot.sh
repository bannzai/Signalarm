#!/usr/bin/env bash
# canvas/*.dc.html の中身の高さを測って heights.json に書き、build.mjs で作り直してから、2 倍の解像度で撮って ../png/ に保存する。
# 冪等: 同じアートボードからは同じ heights.json を書き、同名の PNG を上書きする。
# PNG は実行のたびに文字の縁の描画が少し変わり、バイト単位では一致しないことがある (3 枚の実測で 1 枚あたり 36〜115 画素)。
# agent-browser のセッション名は worktree 名 (~/.claude/documents/rules/agent-browser-session-naming.md)。
# 開けなかった・撮れなかったアートボードが 1 つでもあれば exit 1 で終わる
set -u
CANVAS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git -C "$CANVAS" rev-parse --show-toplevel)"
PNG="$CANVAS/../png"
export AGENT_BROWSER_SESSION="$(basename "$ROOT")"
mkdir -p "$PNG" "$ROOT/tmp"
LOG="$ROOT/tmp/redesign-fable-5-2-shoot.log"
: > "$LOG"
failed=0

# アートボード 1 枚を開いて描画を待つ。開けなければログに残して 1 を返す。
# 待つ 400ms は Web フォントの読み込みと描画の分で、20 枚を撮って切れ・欠けが出なかった値 (実測で詰めた下限ではない)
open_board() {
  if ! agent-browser open "file://$CANVAS/$1" >> "$LOG" 2>&1; then
    echo "$1 open failed" >> "$LOG"
    return 1
  fi
  agent-browser wait 400 >> "$LOG" 2>&1
}

# 1 回目: 高さを測る。アートボードの高さを決め直すため、前回の heights.json を捨てて下限の高さ (build.mjs の PHONE_HEIGHT) で作る
echo '{}' > "$CANVAS/heights.json"
node "$CANVAS/build.mjs" >> "$LOG" 2>&1 || exit 1
# 幅 390 は iPhone の論理解像度の幅。高さは測る前の仮の値で、下限と同じにする。3 つ目の 2 は撮影の倍率 (2 倍)
agent-browser set viewport 390 844 2 >> "$LOG" 2>&1 || failed=1
entries=""
while read -r board_file; do
  open_board "$board_file" || { failed=1; continue; }
  height="$(agent-browser eval 'document.querySelector("[data-root]").scrollHeight' 2>> "$LOG" | tr -dc '0-9')"
  if [ -z "$height" ]; then
    echo "$board_file measure failed" >> "$LOG"
    failed=1
    continue
  fi
  entries="$entries\"$board_file\": $height,"
done < "$CANVAS/files.txt"
echo "{${entries%,}}" > "$CANVAS/heights.json"
node "$CANVAS/build.mjs" >> "$LOG" 2>&1 || exit 1

# 2 回目: 作り直したアートボードの高さ (canvas.json の h) の画面で撮る
while read -r board_file; do
  agent-browser set viewport 390 "$(jq -r --arg board "$board_file" '.boards[$board].h' "$CANVAS/canvas.json")" 2 >> "$LOG" 2>&1 || failed=1
  open_board "$board_file" || { failed=1; continue; }
  if agent-browser screenshot "$PNG/${board_file%.dc.html}.png" >> "$LOG" 2>&1; then
    echo "$board_file exit=0" >> "$LOG"
  else
    echo "$board_file screenshot failed" >> "$LOG"
    failed=1
  fi
done < "$CANVAS/files.txt"
agent-browser close >> "$LOG" 2>&1
echo "ok=$(grep -c 'exit=0' "$LOG") failed=$failed"
exit "$failed"
