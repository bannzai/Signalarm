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

# 準備の git コマンドが失敗した時に止める。準備が欠けたまま進むと、確かめたい検査を通らずに期待どおりの exit code になるケースがある
setup_failed() {
  echo "FAIL テストの準備の git コマンドが失敗した (${BASH_LINENO[0]} 行目)"
  exit 1
}

git init -q --bare -b main "$work_dir/origin.git" || setup_failed
git clone -q "$work_dir/origin.git" "$work_dir/repo" 2>/dev/null || setup_failed
cd "$work_dir/repo" || exit 1
git switch -q -c main 2>/dev/null
git commit -q --allow-empty -m first || setup_failed
git push -q origin HEAD:main || setup_failed
main_sha=$(git rev-parse HEAD)

# main に入っていないコミット
git switch -q -c feature
git commit -q --allow-empty -m feature || setup_failed
feature_sha=$(git rev-parse HEAD)
git switch -q main

failed=0

# 期待する exit code・ケースの名前・スクリプトの引数・ref の種類・ref の名前・コミット・実行の契機 (省くと push) を受け取って実行し、結果を 1 行出す
expect() {
  local want=$1 name=$2 suffix=$3 ref_type=$4 ref_name=$5 sha=$6
  GITHUB_REF_TYPE=$ref_type GITHUB_REF_NAME=$ref_name GITHUB_SHA=$sha GITHUB_EVENT_NAME=${7-push} bash "$script" "$suffix" >/dev/null 2>&1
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
git clone -q "$work_dir/origin.git" "$work_dir/other" 2>/dev/null || setup_failed
git -C "$work_dir/other" commit -q --allow-empty -m newer || setup_failed
git -C "$work_dir/other" push -q origin HEAD:main || setup_failed
expect 0 "web: 手元の origin/main が古くても origin の main のコミット" web tag 202612.21.163002.web "$(git -C "$work_dir/other" rev-parse HEAD)"
expect 0 "web: main の先頭より前のコミットの .web の tag (前の版に戻す時)" web tag 202612.21.163000.web "$main_sha"
expect 0 "server: main の先頭より前のコミットの .server の tag (前の版に戻す時)" server tag 202612.21.163000.server "$main_sha"

expect 1 "コミットが空" web tag 202612.21.163000.web ""
expect 1 "実行の契機が空" web tag 202612.21.163000.web "$main_sha" ""

# 別の clone から origin に tag を付け、この clone の手元には無いままにする
git -C "$work_dir/other" tag 202612.21.163000.web || setup_failed
git -C "$work_dir/other" tag 202612.22.090000.web || setup_failed
git -C "$work_dir/other" tag 202701.01.000000.server || setup_failed
git -C "$work_dir/other" push -q origin refs/tags/202612.21.163000.web refs/tags/202612.22.090000.web refs/tags/202701.01.000000.server || setup_failed
expect 0 "web: push で、同じ末尾のいちばん新しい tag" web tag 202612.22.090000.web "$main_sha"
expect 0 "web: push で、origin のどの .web の tag よりも新しい tag (末尾の違う tag はより新しい)" web tag 202612.22.090001.web "$main_sha"
expect 1 "web: push で、同じ末尾のより新しい tag が origin にある" web tag 202612.21.163000.web "$main_sha"
expect 1 "web: push で、1 秒だけ新しい tag が origin にある" web tag 202612.22.085959.web "$main_sha"
expect 0 "web: 手動の起動では、より新しい tag があっても通る (前の版に戻す時)" web tag 202612.21.163000.web "$main_sha" workflow_dispatch
expect 0 "server: push で、より新しい .web の tag があっても .server のいちばん新しい tag" server tag 202701.01.000000.server "$main_sha"
expect 1 "server: push で、同じ末尾のより新しい tag が origin にある" server tag 202612.31.235959.server "$main_sha"

# main に無いコミットに、origin/main のどの .web の tag よりも新しい tag を付ける (配布されない tag)
git tag 202612.23.000000.web "$feature_sha" || setup_failed
git push -q origin refs/tags/202612.23.000000.web || setup_failed
expect 0 "web: push で、より新しい tag が main に無いコミットのものだけなら通る" web tag 202612.22.090001.web "$main_sha"
expect 1 "web: push で、main に無いコミットのいちばん新しい tag" web tag 202612.23.000000.web "$feature_sha"

# tag の一覧だけが失敗する git を PATH の先頭に置く (一覧を取れない時に、より新しい tag が無いものとして通さないことを確かめる)
mkdir "$work_dir/failing-tag-list-bin" || setup_failed
real_git=$(command -v git)
cat > "$work_dir/failing-tag-list-bin/git" <<FAKE_GIT
#!/bin/bash
if [ "\$1" = "tag" ]; then
  exit 128
fi
exec "$real_git" "\$@"
FAKE_GIT
chmod +x "$work_dir/failing-tag-list-bin/git" || setup_failed
PATH="$work_dir/failing-tag-list-bin:$PATH" expect 1 "web: push で、tag の一覧を取れない" web tag 202612.22.090001.web "$main_sha"
PATH="$work_dir/failing-tag-list-bin:$PATH" expect 0 "web: 手動の起動では、tag の一覧を取れなくても通る (一覧を使わない)" web tag 202612.21.163000.web "$main_sha" workflow_dispatch

if [ "$failed" = 0 ]; then
  echo "ALL PASS"
fi
exit "$failed"
