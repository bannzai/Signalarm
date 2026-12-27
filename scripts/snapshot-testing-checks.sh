#!/usr/bin/env bash
# .github/workflows/snapshot-testing.yml の合否と、上げてよい画像かの判定。テスト: scripts/test/test-snapshot-testing-checks.sh
# Usage:
#   snapshot-testing-checks.sh tests-ran <xcodebuild のログ>
#     テストが 1 件以上流れていれば exit 0。テストの名前を変えて 1 件も流れなくなった時に、比べないまま成功させないため
#   snapshot-testing-checks.sh recorded-all <xcodebuild のログ>
#     撮り直しで全部の画面を撮れていれば exit 0。swift-snapshot-testing は撮り直した画面を 1 枚ずつテストの失敗として報告するため、
#     失敗の合計と撮った枚数が同じなら、撮れなかった画面 (撮る前のエラー・テストの異常終了) は無い
#   snapshot-testing-checks.sh set-aside-recorded <基準画像のディレクトリ> <app-screens の結果>
#     今回の画像で置き換える側の基準画像を <ディレクトリ>.previous に退避する。無くなった画面の古い画像を artifact に残さないため
#   snapshot-testing-checks.sh result <event 名> <撮り直しだけなら true> <app-screens の結果> <landing-page の結果>
#     2 つの比較が期待どおりなら exit 0。アプリの画面を飛ばしてよいのは PR の push だけ。撮り直しだけの時は比べていないため exit 1
# 判定が外れた時は exit 1、引数の誤りは exit 2
set -euo pipefail

# 判定が外れた理由 ($1) を GitHub Actions のエラーの注釈として出し、exit 1 で終える
fail() {
  echo "::error::$1"
  exit 1
}

case "${1:-}:$#" in
  tests-ran:2)
    grep -Eq 'Test run with [1-9][0-9]* tests? ' "$2" || fail "$2: snapshot テストが 1 件も流れていない"
    ;;
  recorded-all:2)
    issue_count="$(sed -nE 's/.*Test run with [1-9][0-9]* tests? .* with ([0-9]+) issues?\..*/\1/p' "$2")"
    recorded_count="$(grep -c 'Automatically recorded snapshot' "$2" || true)"
    [ "$recorded_count" -gt 0 ] && [ "$issue_count" = "$recorded_count" ] ||
      fail "$2: 撮れなかった画面がある (撮った枚数 $recorded_count / 失敗の合計 ${issue_count:-不明})"
    ;;
  set-aside-recorded:3)
    mkdir -p "$2.previous"
    if [ -d "$2/landing" ]; then mv "$2/landing" "$2.previous/landing"; fi
    if [ "$3" != skipped ] && [ -d "$2/app" ]; then mv "$2/app" "$2.previous/app"; fi
    ;;
  result:5)
    expected_app_result=success
    if [ "$2" = pull_request ]; then expected_app_result=skipped; fi
    echo "app-screens: $4 (期待: $expected_app_result) / landing-page: $5"
    [ "$4" = "$expected_app_result" ] || fail "アプリの画面の比較が期待どおりに終わっていない"
    [ "$5" = success ] || fail "公開サイトのページの比較が成功していない"
    [ "$3" = false ] || fail "撮り直しは成功したが、基準画像と比べていない。artifact を取り込んだ commit で比較を流す"
    ;;
  *)
    sed -n '3,13p' "$0" >&2
    exit 2
    ;;
esac
