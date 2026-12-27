#!/usr/bin/env bash
# scripts/snapshot-testing-checks.sh の判定を確かめる。
# Usage: bash scripts/test/test-snapshot-testing-checks.sh
# 一時ディレクトリだけに書き、何度実行しても同じ結果になる
set -uo pipefail

checks="$(cd "$(dirname "$0")/.." && pwd)/snapshot-testing-checks.sh"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT
pass=0
fail=0

# 引数: 期待する終了コード・テストの説明・スクリプトに渡す引数。終了コードが期待どおりなら PASS として数える
expect() {
  local expected_code="$1" description="$2" code=0
  shift 2
  bash "$checks" "$@" > "$work/out.log" 2>&1 || code=$?
  if [ "$code" -eq "$expected_code" ]; then
    echo "PASS: $description"
    pass=$((pass + 1))
  else
    echo "FAIL: $description (exit=${code} / 期待は exit=${expected_code})"
    sed 's/^/  | /' "$work/out.log"
    fail=$((fail + 1))
  fi
}

# 引数: テストの説明・期待するファイルの一覧 (空白区切り。1 つも無いことを期待する時は空)・一覧を取るディレクトリ
expect_files() {
  local actual
  actual="$(cd "$3" && find . -type f | sort | tr '\n' ' ')"
  if [ "${actual% }" = "$2" ]; then
    echo "PASS: $1"
    pass=$((pass + 1))
  else
    echo "FAIL: $1 (実際: $actual / 期待: $2)"
    fail=$((fail + 1))
  fi
}

# ログの行は CI の実行 (run 51801624946) の出力の形
log="$work/xcodebuild.log"
recorded='↳ home: Record mode is on. Automatically recorded snapshot: …'

echo '✔ Test run with 5 tests in 1 suite passed after 20.1 seconds.' > "$log"
expect 0 "テストが流れて成功した" tests-ran "$log"
echo '✘ Test run with 1 test in 1 suite failed after 1.0 seconds with 1 issue.' > "$log"
expect 0 "1 件だけ流れた" tests-ran "$log"
echo '✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.' > "$log"
expect 1 "0 件しか流れていない" tests-ran "$log"
echo '** TEST EXECUTE SUCCEEDED **' > "$log"
expect 1 "流れた件数の行が無い" tests-ran "$log"

printf '%s\n' "$recorded" "$recorded" '✘ Test run with 5 tests in 1 suite failed after 19.8 seconds with 2 issues.' > "$log"
expect 0 "全部の画面を撮った" recorded-all "$log"
printf '%s\n' "$recorded" '✘ Test run with 1 test in 1 suite failed after 1.0 seconds with 1 issue.' > "$log"
expect 0 "1 枚の画面を撮った" recorded-all "$log"
printf '%s\n' "$recorded" '✘ Test run with 5 tests in 1 suite failed after 19.8 seconds with 2 issues.' > "$log"
expect 1 "撮る前のエラーが 1 件ある" recorded-all "$log"
printf '%s\n' "$recorded" > "$log"
expect 1 "テストが途中で異常終了した" recorded-all "$log"
echo '✔ Test run with 5 tests in 1 suite passed after 1.0 seconds.' > "$log"
expect 1 "1 枚も撮っていない" recorded-all "$log"

for app_result in skipped success; do
  mkdir -p "$work/$app_result/app/ja" "$work/$app_result/landing"
  touch "$work/$app_result/app/ja/home.png" "$work/$app_result/landing/index.png"
  expect 0 "基準画像を退避する (app-screens は $app_result)" set-aside-recorded "$work/$app_result" "$app_result"
done
expect_files "PR の push ではアプリの基準画像を残す" "./app/ja/home.png" "$work/skipped"
expect_files "アプリも比べた時は両方を退避する" "./app/ja/home.png ./landing/index.png" "$work/success.previous"
expect_files "アプリも比べた時は元の場所に 1 枚も残さない" "" "$work/success"
mkdir -p "$work/empty"
expect 0 "基準画像がまだ無い" set-aside-recorded "$work/empty" success

expect 0 "PR の push で、アプリを飛ばして紹介ページが成功" result pull_request false skipped success
expect 1 "PR の push で、紹介ページだけ失敗" result pull_request false skipped failure
expect 0 "手動起動で両方成功" result workflow_dispatch false success success
expect 1 "手動起動でアプリを飛ばした" result workflow_dispatch false skipped success
expect 1 "手動起動でアプリだけ失敗" result workflow_dispatch false failure success
expect 1 "手動起動で紹介ページだけ失敗" result workflow_dispatch false success failure
expect 1 "main への push でアプリを飛ばした" result push false skipped success
expect 1 "両方失敗" result workflow_dispatch false failure failure
expect 1 "撮り直しだけの手動起動で両方成功" result workflow_dispatch true success success
expect 2 "引数が足りない" result push
expect 2 "知らない判定の名前" unknown

echo "PASS: $pass / FAIL: $fail"
[ "$fail" -eq 0 ]
