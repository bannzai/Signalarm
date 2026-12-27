#!/bin/bash
# scripts/release/check-release-ref.sh のテスト。
# 一時ディレクトリに「origin」役の bare リポジトリと作業用の clone を作って実行するので、GitHub には通信しない。
#
# 使い方: bash scripts/release/test/test-check-release-ref.sh
# 全件通れば "ALL PASS" を出して exit 0、1 件でも落ちれば exit 1。
set -uo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/check-release-ref.sh"
work_dir=$(mktemp -d)

# runner には git の利用者の設定が無いため、コミットの作者を環境変数で渡す
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

git init -q --bare -b main "$work_dir/origin.git"
git clone -q "$work_dir/origin.git" "$work_dir/repo" 2>/dev/null
cd "$work_dir/repo" || exit 1
git switch -q -c main 2>/dev/null
git commit -q --allow-empty -m first
git push -q origin HEAD:main
main_sha=$(git rev-parse HEAD)

# main に入っていないコミット
git switch -q -c feature
git commit -q --allow-empty -m feature
feature_sha=$(git rev-parse HEAD)
git switch -q main

failed=0

# 期待する exit code と、スクリプトの引数・ref の種類・名前・コミットを受け取って実行し、結果を 1 行出す
expect() {
  local want=$1 name=$2 suffix=$3 ref_type=$4 ref_name=$5 sha=$6
  GITHUB_REF_TYPE=$ref_type GITHUB_REF_NAME=$ref_name GITHUB_SHA=$sha bash "$script" "$suffix" >/dev/null 2>&1
  local got=$?
  if [ "$got" = "$want" ]; then
    echo "PASS $name"
  else
    echo "FAIL $name (want exit $want, got $got)"
    failed=1
  fi
}

expect 0 "web: main のコミットの .web の tag" web tag 202612.21.163000.web "$main_sha"
expect 0 "server: main のコミットの .server の tag" server tag 202612.21.163000.server "$main_sha"
expect 1 "web: main に無いコミットの .web の tag" web tag 202612.21.163001.web "$feature_sha"
expect 1 "server: main に無いコミットの .server の tag" server tag 202612.21.163001.server "$feature_sha"
expect 1 "web: ブランチの実行" web branch main "$main_sha"
expect 1 "web: .web の tag の形の名前のブランチの実行" web branch 202612.21.163000.web "$main_sha"
expect 1 "server: .server の tag の形の名前のブランチの実行" server branch 202612.21.163000.server "$main_sha"
expect 1 "web: アプリ用の tag" web tag 202612.21.163000 "$main_sha"
expect 1 "web: .server の tag" web tag 202612.21.163000.server "$main_sha"
expect 1 "server: .web の tag" server tag 202612.21.163000.web "$main_sha"
expect 1 "web: 形の違う tag" web tag v1.0.0.web "$main_sha"
expect 1 "web: .web の後ろに文字が続く tag" web tag 202612.21.163000.webx "$main_sha"
expect 1 "web: 区切りが . でない tag" web tag 202612x21x163000xweb "$main_sha"
expect 1 "引数なし" "" tag 202612.21.163000.web "$main_sha"
expect 1 "web でも server でもない引数" app tag 202612.21.163000.app "$main_sha"

# 別の clone から origin の main を進め、この clone の origin/main を古いままにする
git clone -q "$work_dir/origin.git" "$work_dir/other" 2>/dev/null
git -C "$work_dir/other" commit -q --allow-empty -m newer
git -C "$work_dir/other" push -q origin HEAD:main
expect 0 "web: 手元の origin/main が古くても origin の main のコミット" web tag 202612.21.163002.web "$(git -C "$work_dir/other" rev-parse HEAD)"
expect 0 "web: main の先頭より前のコミットの .web の tag (前の版に戻す時)" web tag 202612.21.163000.web "$main_sha"
expect 0 "server: main の先頭より前のコミットの .server の tag (前の版に戻す時)" server tag 202612.21.163000.server "$main_sha"

if [ "$failed" = 0 ]; then
  echo "ALL PASS"
fi
exit "$failed"
