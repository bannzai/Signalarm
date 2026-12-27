#!/bin/bash
# 本番に配布してよい ref かを、配布の前に確かめるスクリプト。
# GitHub Actions の配布の workflow (pages-deploy.yml・api-proxy-deploy.yml) が、配布のコマンドより前の step で呼ぶ。
# 次のどちらかに当たれば exit 1 で終わり、配布の step に進ませない。
#   - 実行の ref が `202612.21.163000.<末尾>` の形の tag でない
#     (workflow_dispatch でブランチや別の形の tag を指定した実行は、本番に配布しない)
#   - tag のコミットが origin/main に含まれない
#     (main に入っていないコミットを本番に出さない)
# 何も書き換えないので何度実行してもよい。
#
# 使い方 (workflow の中。checkout は fetch-depth: 0 にしておく):
#   bash scripts/release/check-release-ref.sh <末尾>
#     <末尾> … 配布するものの tag の末尾。紹介サイトは web、API の中継の Worker は server
# 読む環境変数 (GitHub Actions が設定する):
#   GITHUB_REF_TYPE  … "tag" か "branch"
#   GITHUB_REF_NAME  … tag 名かブランチ名
#   GITHUB_SHA       … 実行するコミット
# 手元で試す時は、上の 3 つを自分で渡して Git リポジトリの中で実行する。
set -euo pipefail

suffix="${1:-}"
if [[ "$suffix" != "web" && "$suffix" != "server" ]]; then
  echo "::error::引数に tag の末尾 (web か server) が要る。渡されたのは '${suffix}'"
  exit 1
fi

: "${GITHUB_REF_TYPE:?GITHUB_REF_TYPE が要る}"
: "${GITHUB_REF_NAME:?GITHUB_REF_NAME が要る}"
: "${GITHUB_SHA:?GITHUB_SHA が要る}"

if [[ "$GITHUB_REF_TYPE" != "tag" || ! "$GITHUB_REF_NAME" =~ ^[0-9]+\.[0-9]+\.[0-9]+\."$suffix"$ ]]; then
  echo "::error::本番に配布するのは末尾が .${suffix} の tag (例: 202612.21.163000.${suffix}) だけ。今の ref は ${GITHUB_REF_TYPE} の ${GITHUB_REF_NAME}"
  exit 1
fi

# tag の push で checkout した時、origin/main が手元に無い・古い場合があるため取り直す
git fetch --no-tags origin +refs/heads/main:refs/remotes/origin/main

if ! git merge-base --is-ancestor "$GITHUB_SHA" origin/main; then
  echo "::error::tag ${GITHUB_REF_NAME} のコミット ${GITHUB_SHA} が origin/main に含まれないため配布しない"
  exit 1
fi

echo "tag ${GITHUB_REF_NAME} (${GITHUB_SHA}) は origin/main に含まれる"
