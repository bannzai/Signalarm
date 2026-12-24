#!/usr/bin/env bash
# build.mjs が生成したアートボードの高さを実測して heights.json に書き、build.mjs を再実行して高さを固定してから、
# 各アートボードを 2x で撮影して ../png/ に保存する (冪等: 同名の PNG と heights.json を上書きする)。
# agent-browser のセッション名は worktree 名 (~/.claude/documents/rules/agent-browser-session-naming.md)。
# build.mjs の失敗では撮影せずに exit 1 で止まる。set viewport・open・wait・高さの測定・Web フォントの読み込み・撮影に 1 つでも失敗があれば、残りのアートボードを続けた後に exit 1 で終わる。
# 1 回目の build.mjs か高さの測定に失敗した時は、heights.json と生成物を撮影の前の高さに戻す。
set -u
CANVAS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$CANVAS/../../.." && pwd)"
PNG="$CANVAS/../png"
SESSION="$(basename "$ROOT")-redesign"
mkdir -p "$PNG" "$ROOT/tmp"
LOG="$ROOT/tmp/shoot-redesign-opus-5-5.log"
: > "$LOG"
failed=0
# アートボードのファイル名を受け取り、build.mjs が canvas.json に書いたそのボードの「幅 高さ」を出す
board_size() { jq -r --arg artboard_file "$1" '.boards[$artboard_file] | "\(.w) \(.h)"' "$CANVAS/canvas.json"; }
# この作業用のセッションで agent-browser を実行し、出力をログへ足す
run_agent_browser() { agent-browser --session "$SESSION" "$@" >> "$LOG" 2>&1; }
# 開いているページの Web フォントが 1 つ以上読み込めていて、読み込み中・失敗のものが無ければ exit 0。
# document.fonts.status は face が 0 個 (スタイルシートを取得できなかった時) でも loaded になるため、face の数と各 face の状態も見る。
# 3 書体すべてを必須にしないのは、Noto Sans JP が unicode-range で分割され、使う文字の無い書体は読み込まれないため
fonts_loaded() { agent-browser --session "$SESSION" eval "document.fonts.status === 'loaded' && document.fonts.size > 0 && [...document.fonts].every(f => f.status !== 'error') && [...document.fonts].some(f => f.status === 'loaded')" 2>>"$LOG" | tail -1 | grep -qx true; }

# 1 回目: 高さを測る (heights.json を空にしてから生成し直し、min-height の状態で測る)。
# 1 回目の build.mjs か 1 つでも高さの測定に失敗した時は、測る前の heights.json に戻してから生成し直す
cp "$CANVAS/heights.json" "$ROOT/tmp/heights.before-shoot.json"
measure_failed=0
echo '{}' > "$CANVAS/heights.json"
node "$CANVAS/build.mjs" >> "$LOG" 2>&1 || { mv "$ROOT/tmp/heights.before-shoot.json" "$CANVAS/heights.json"; node "$CANVAS/build.mjs" >> "$LOG" 2>&1; exit 1; }
printf '{\n' > "$ROOT/tmp/heights.tmp"
first=1
while read -r artboard_file; do
  [ "$artboard_file" = "Main.dc.html" ] && continue
  # 高さを測る大きさは、heights.json を空にして生成した canvas.json のアートボードの幅と最小の高さ。1x で測る
  run_agent_browser set viewport $(board_size "$artboard_file") 1 || { failed=1; measure_failed=1; }
  run_agent_browser open "file://$CANVAS/$artboard_file" || { echo "$artboard_file open failed" >> "$LOG"; failed=1; measure_failed=1; continue; }
  # Google Fonts の Web フォントが読み込まれて行の折り返しが決まるのを待つ。600ms で測った高さが 2 回目の撮影の見た目と一致した (PNG で確かめた)
  run_agent_browser wait 600 || { failed=1; measure_failed=1; }
  artboard_height="$(agent-browser --session "$SESSION" eval "Math.ceil(document.querySelector('[data-root]').scrollHeight)" 2>>"$LOG" | tail -1 | tr -dc '0-9')"
  [ -n "$artboard_height" ] || { echo "$artboard_file measure failed" >> "$LOG"; failed=1; measure_failed=1; continue; }
  fonts_loaded || { echo "$artboard_file fonts not loaded" >> "$LOG"; failed=1; measure_failed=1; continue; }
  [ "$first" = 1 ] || printf ',\n' >> "$ROOT/tmp/heights.tmp"
  printf '  "%s": %s' "$artboard_file" "$artboard_height" >> "$ROOT/tmp/heights.tmp"
  first=0
done < "$CANVAS/files.txt"
printf '\n}\n' >> "$ROOT/tmp/heights.tmp"
if [ "$measure_failed" = 1 ]; then mv "$ROOT/tmp/heights.before-shoot.json" "$CANVAS/heights.json"; else mv "$ROOT/tmp/heights.tmp" "$CANVAS/heights.json"; fi
node "$CANVAS/build.mjs" >> "$LOG" 2>&1 || exit 1

# 2 回目: 高さを固定した状態で撮影する
while read -r artboard_file; do
  artboard_name="${artboard_file%.dc.html}"
  # 撮る大きさは build.mjs が canvas.json に書いたアートボードの幅と高さ (高さは heights.json を反映した後の値)
  run_agent_browser set viewport $(board_size "$artboard_file") 2 || failed=1
  run_agent_browser open "file://$CANVAS/$artboard_file" || { echo "$artboard_name open failed" >> "$LOG"; failed=1; continue; }
  # viewport を変えた後の再描画とフォントの読み込みの分、高さを測る時より 200ms 長く待つ。800ms で 25 枚とも文字が既定の書体のまま写ったものは無かった
  run_agent_browser wait 800 || failed=1
  fonts_loaded || { echo "$artboard_name fonts not loaded" >> "$LOG"; failed=1; continue; }
  if run_agent_browser screenshot "$PNG/$artboard_name.png"; then echo "$artboard_name exit=0" >> "$LOG"; else echo "$artboard_name screenshot failed" >> "$LOG"; failed=1; fi
done < "$CANVAS/files.txt"
run_agent_browser close
echo "ok=$(grep -c 'exit=0' "$LOG") failed=$failed"
exit "$failed"
