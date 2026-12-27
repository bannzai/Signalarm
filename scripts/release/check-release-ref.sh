#!/bin/bash
# 本番に配布してよい ref かを、配布の前に確かめるスクリプト。
# GitHub Actions の配布の workflow (pages-deploy.yml・api-proxy-deploy.yml) が、配布のコマンドより前の step で呼ぶ。
# 次のいずれかに当たれば exit 1 で終わり、配布の step に進ませない。
#   - 実行の ref が `202612.21.163000.<末尾>` の形の tag でない
#     (workflow_dispatch でブランチや別の形の tag を指定した実行は、本番に配布しない)
#   - tag のコミットが origin/main に含まれない
#     (main に入っていないコミットを本番に出さない)
#   - tag の push で起動した実行で、同じ末尾のより新しい tag が origin にある
#     (比べるのは origin/main に含まれるコミットの tag だけ。main に無いコミットの tag は配布されないため)
#     (続けて付けた 2 つの tag の実行の順が入れ替わっても、古い tag の配布が新しい tag の配布を上書きしない。
#      GitHub Actions は同じ concurrency の group の実行の順を保証しない:「ordering is not guaranteed」
#      https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency )
#     tag の一覧を取れない時も、より新しい tag が無いとは言えないため配布しない。
#     前の版に戻すための手動の起動 (workflow_dispatch) では確かめない
# 何も書き換えないので何度実行してもよい。
#
# 使い方 (workflow の中。checkout は fetch-depth: 0 にしておく):
#   bash scripts/release/check-release-ref.sh <末尾>
#     <末尾> … 配布するものの tag の末尾。紹介サイトは web、API の中継の Worker は server
# 読む環境変数 (GitHub Actions が設定する):
#   GITHUB_REF_TYPE  … "tag" か "branch"
#   GITHUB_REF_NAME  … tag 名かブランチ名
#   GITHUB_SHA       … 実行するコミット
#   GITHUB_EVENT_NAME … 実行の契機。"push" か "workflow_dispatch"
# 手元で試す時は、上の 4 つを自分で渡して Git リポジトリの中で実行する。
set -euo pipefail

suffix="${1:-}"
if [[ "$suffix" != "web" && "$suffix" != "server" ]]; then
  echo "::error::引数に tag の末尾 (web か server) が要る。渡されたのは '${suffix}'"
  exit 1
fi

: "${GITHUB_REF_TYPE:?GITHUB_REF_TYPE が要る}"
: "${GITHUB_REF_NAME:?GITHUB_REF_NAME が要る}"
: "${GITHUB_SHA:?GITHUB_SHA が要る}"
: "${GITHUB_EVENT_NAME:?GITHUB_EVENT_NAME が要る}"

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

if [[ "$GITHUB_EVENT_NAME" == "push" ]]; then
  git fetch --tags --force origin
  if ! merged_tags=$(git tag -l "*.${suffix}" --merged origin/main); then
    echo "::error::origin/main に含まれる tag の一覧を取れないため、tag ${GITHUB_REF_NAME} は配布しない"
    exit 1
  fi
  newest_tag=$({ grep -E "^[0-9]+\.[0-9]+\.[0-9]+\.${suffix}$" <<<"$merged_tags" || true; echo "$GITHUB_REF_NAME"; } | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)
  if [[ "$newest_tag" != "$GITHUB_REF_NAME" ]]; then
    echo "::error::より新しい tag ${newest_tag} があるため、tag ${GITHUB_REF_NAME} は配布しない (前の版に戻す時は gh workflow run で tag を指定する)"
    exit 1
  fi
fi

echo "tag ${GITHUB_REF_NAME} (${GITHUB_SHA}) は origin/main に含まれる"
