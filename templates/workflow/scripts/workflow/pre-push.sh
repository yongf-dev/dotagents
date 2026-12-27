#!/usr/bin/env bash
# 通用推送前门禁（由 .githooks/pre-push 或 .husky/pre-push 调用）：
#   0. fetch 推送远端主干，禁止非快进推送
#   1. 高风险改动禁止直推主干
#   2. 高风险改动必须存在该提交的「结论：通过」审核记录
#   3. 待推提交必须是当前 HEAD 且工作区干净，再跑 make verify
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh

push_refs="$(cat)"
remote="${1:-origin}"
# 不信任外部传入的 DEFAULT_BRANCH 环境变量，防绕过主干直推保护
unset DEFAULT_BRANCH

remote_heads=""
if ! remote_heads="$(git ls-remote --heads "$remote" 2>/dev/null)"; then
  echo "❌ pre-push：无法连接远端 ${remote}，拒绝在离线/过期基线上判级" >&2
  exit 1
fi
default_branch="$(git config --local --get workflow.defaultBranch || true)"
if [ -z "$default_branch" ]; then
  if [ -n "$remote_heads" ]; then
    symref_out=""
    if ! symref_out="$(git ls-remote --symref "$remote" HEAD 2>/dev/null)"; then
      echo "❌ pre-push：无法查询非空远端 ${remote} 的 HEAD，拒绝在不确定默认分支时推送" >&2
      exit 1
    fi
    default_branch="$(printf '%s\n' "$symref_out" | awk '$1 == "ref:" && $3 == "HEAD" && sub("^refs/heads/", "", $2) == 1 { print $2; exit }')"
    if [ -z "$default_branch" ]; then
      echo "❌ pre-push：无法确定非空远端 ${remote} 的默认分支，请在本地配置 git config --local workflow.defaultBranch <branch>" >&2
      exit 1
    fi
  else
    default_branch="master"
  fi
fi
DEFAULT_BRANCH="$default_branch"
export DEFAULT_BRANCH
export BASE_REF="$remote/$DEFAULT_BRANCH"

remote_is_empty=0
if [ -z "$remote_heads" ]; then
  remote_is_empty=1
elif printf '%s\n' "$remote_heads" | awk '{print $2}' | grep -qxF "refs/heads/${DEFAULT_BRANCH}"; then
  git fetch --quiet "$remote" "$DEFAULT_BRANCH" || { echo "❌ pre-push：无法 fetch ${remote}/${DEFAULT_BRANCH}，拒绝在过期基线上判级" >&2; exit 1; }
else
  echo "❌ pre-push：远端 ${remote} 已有其他分支但缺少默认分支 ${DEFAULT_BRANCH}，请核对 DEFAULT_BRANCH 配置或先初始化主干" >&2
  exit 1
fi

zero="0000000000000000000000000000000000000000"
head_sha="$(git rev-parse HEAD)"
verify_needed=0
while read -r _local_ref local_sha remote_ref _remote_sha; do
  [ -z "${local_sha:-}" ] || [ "$local_sha" = "$zero" ] && continue
  case "$remote_ref" in refs/heads/*) ;; *) continue ;; esac

  if [ "$remote_is_empty" = 1 ]; then
    if [ "$remote_ref" != "refs/heads/${DEFAULT_BRANCH}" ] || [ "$_remote_sha" != "$zero" ]; then
      echo "❌ pre-push：全新空远端 ${remote} 尚无默认分支 ${DEFAULT_BRANCH}，请先推送初始化 ${DEFAULT_BRANCH} 基线" >&2
      exit 1
    fi
    if [ "$local_sha" != "$head_sha" ] || [ -n "$(git status --porcelain)" ]; then
      echo "❌ 待推提交 ${local_sha:0:8} 不是当前 HEAD 或工作区不干净（含未跟踪文件）：请切到该分支并保持工作区干净后推送" >&2
      exit 1
    fi
    echo "🔍 pre-push：首次初始化空远端主干 ${DEFAULT_BRANCH}（${local_sha:0:8}），执行 make verify"
    verify_needed=1
    continue
  fi

  if [ "$_remote_sha" != "$zero" ] && ! git merge-base --is-ancestor "$_remote_sha" "$local_sha" 2>/dev/null; then
    echo "❌ 非快进推送（含强推/回退）被禁止：${remote_ref#refs/heads/} 远端 ${_remote_sha:0:8} 不是待推提交的祖先" >&2
    exit 1
  fi

  risk_out="$(scripts/workflow/risk.sh --head "$local_sha")"
  risk="${risk_out%%$'\n'*}"
  echo "🔍 pre-push：${local_sha:0:8} → ${remote_ref#refs/heads/}，风险 ${risk}"

  if [ "$risk" = high ]; then
    if [ "$remote_ref" = "refs/heads/${DEFAULT_BRANCH}" ]; then
      echo "❌ $(msg "Direct push of high-risk changes to ${DEFAULT_BRANCH} is blocked; use a branch + PR." "高风险改动禁止直推 ${DEFAULT_BRANCH}，请走分支 + PR。判定依据：")" >&2
      printf '%s\n' "$risk_out" | tail -n +2 | sed 's/^/   /' >&2
      exit 1
    fi
    record=".review/$local_sha.md"
    line1="$(head -n 1 "$record" 2>/dev/null || true)"
    line2="$(sed -n 2p "$record" 2>/dev/null || true)"
    line4="$(sed -n 4p "$record" 2>/dev/null || true)"
    if { [ "$line2" != "提交：$local_sha" ] && [ "$line2" != "Commit: $local_sha" ]; } \
      || { [ "$line4" != '结论：通过' ] && [ "$line4" != 'Verdict: PASS' ]; } \
      || ! printf '%s\n' "$line1" | grep -qE '^(审核执行方：|Executor: ).+'; then
      echo "❌ $(msg "Missing valid passing review record for ${local_sha:0:8}: run 'make review' first (${record})" "缺少提交 ${local_sha:0:8} 的有效审核通过记录：先运行 make review（或由 agy 独立复核写入 ${record}）")" >&2
      exit 1
    fi
    echo "   $(msg "Review record:" "审核记录：") $line1"
  fi

  if [ "$risk" != none ]; then
    if [ "$local_sha" != "$head_sha" ] || [ -n "$(git status --porcelain)" ]; then
      echo "❌ 待推提交 ${local_sha:0:8} 不是当前 HEAD 或工作区不干净（含未跟踪文件）：请切到该分支并保持工作区干净后推送" >&2
      exit 1
    fi
    verify_needed=1
  fi
done <<< "$push_refs"

[ "$verify_needed" = 1 ] && make verify
exit 0
