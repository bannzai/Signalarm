#!/usr/bin/env bash
# run-tests.sh が、呼び出し元の NODE_OPTIONS で指定された作業ディレクトリの JS を実行しないことのテスト。
# 実行: bash design_handoff/redesign-opus-5-5/canvas/test/test-node-options-ignored.sh (全件が通れば exit 0)
set -u
TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(cd "$TEST_DIR/../../../.." && pwd)/tmp/redesign-opus-5-5-node-options-test"
# preload.js が実行されるたびに 1 行足すファイル
PRELOADED="$WORK/preloaded.txt"
mkdir -p "$WORK"
cd "$WORK" || exit 1
printf 'require("node:fs").appendFileSync(require("node:path").join(__dirname, "preloaded.txt"), "preloaded\\n");\n' > preload.js
export NODE_OPTIONS="--require ./preload.js"
fail=0

# NODE_OPTIONS を残した node では preload.js が動くことを先に見る。動かない環境では、下の確認が何も確かめずに通るため
: > "$PRELOADED"
node "$TEST_DIR/fonts-ready.mjs" "$TEST_DIR/../shoot-artboards.sh" loaded loaded > /dev/null
[ -s "$PRELOADED" ] || { echo "FAIL NODE_OPTIONS を残した node で preload.js が動かない"; fail=1; }

: > "$PRELOADED"
bash "$TEST_DIR/run-tests.sh" || { echo "FAIL NODE_OPTIONS がある環境で run-tests.sh が失敗した"; fail=1; }
[ -s "$PRELOADED" ] && { echo "FAIL run-tests.sh が作業ディレクトリの preload.js を $(wc -l < "$PRELOADED" | tr -d ' ') 回実行した"; fail=1; }

[ "$fail" = 0 ] && echo "PASS run-tests.sh は呼び出し元の NODE_OPTIONS の JS を実行しない"
exit "$fail"
