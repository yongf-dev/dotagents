#!/usr/bin/env bash
# Fail-closed pre-push gate (invoked by .githooks/pre-push or .husky/pre-push):
#   0. Verify push target URL default branch & fetch baseline; block non-fast-forward pushes
#   1. Block direct pushes of high-risk changes to the default branch
#   2. Require a SHA-bound passing review record (strict executor allowlist) for high-risk changes
#   3. Require clean working tree at HEAD and run 'make verify'
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# Never trust caller-supplied DEFAULT_BRANCH / BASE_REF / WORKFLOW_DIR env vars (anti-spoofing)
unset DEFAULT_BRANCH BASE_REF WORKFLOW_DIR
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh

push_refs="$(cat)"
remote="${1:-origin}"
remote_url="${2:-$remote}"
unset DEFAULT_BRANCH BASE_REF WORKFLOW_DIR

remote_heads=""
if ! remote_heads="$(git ls-remote --heads "$remote_url" 2>/dev/null)"; then
  echo "❌ $(msg "pre-push: cannot reach remote '${remote}'; refusing to classify risk against a stale/offline baseline" "pre-push：无法连接远端 ${remote}，拒绝在离线/过期基线上判级")" >&2
  exit 1
fi

remote_has_branch() {
  awk -v t="refs/heads/$1" '$2 == t { f=1 } END { exit !f }' <<< "$remote_heads"
}

default_branch="$(git config --local --get workflow.defaultBranch || true)"
if [ -n "$remote_heads" ]; then
  symref_out=""
  if ! symref_out="$(git ls-remote --symref "$remote_url" HEAD 2>/dev/null)"; then
    echo "❌ $(msg "pre-push: cannot query HEAD symref on non-empty remote '${remote}'; refusing push" "pre-push：无法查询非空远端 ${remote} 的 HEAD，拒绝在不确定默认分支时推送")" >&2
    exit 1
  fi
  remote_default_branch="$(printf '%s\n' "$symref_out" | awk '$1 == "ref:" && $3 == "HEAD" && sub("^refs/heads/", "", $2) == 1 { print $2; exit }')"
  if [ -n "$remote_default_branch" ]; then
    if [ -n "$default_branch" ] && [ "$default_branch" != "$remote_default_branch" ]; then
      if remote_has_branch "$default_branch"; then
        echo "❌ $(msg "pre-push: local workflow.defaultBranch (${default_branch}) disagrees with remote '${remote}' HEAD (${remote_default_branch}); unset or align local config" "pre-push：本地 workflow.defaultBranch (${default_branch}) 与远端 ${remote} 默认分支 (${remote_default_branch}) 不一致，请更新或清除本地配置：git config --local --unset workflow.defaultBranch")" >&2
        exit 1
      else
        echo "❌ $(msg "pre-push: remote '${remote}' has branches but lacks configured default branch '${default_branch}'" "pre-push：远端 ${remote} 已有其他分支但缺少默认分支 ${default_branch}，请核对 DEFAULT_BRANCH 配置或先初始化主干")" >&2
        exit 1
      fi
    fi
    default_branch="$remote_default_branch"
  elif [ -z "$default_branch" ]; then
    echo "❌ $(msg "pre-push: cannot determine default branch of non-empty remote '${remote}'; run 'git config --local workflow.defaultBranch <branch>'" "pre-push：无法确定非空远端 ${remote} 的默认分支，请在本地配置 git config --local workflow.defaultBranch <branch>")" >&2
    exit 1
  else
    # Remote HEAD is detached: if main and/or master exists on remote, workflow.defaultBranch must match it
    has_main=0; has_master=0
    remote_has_branch "main" && has_main=1
    remote_has_branch "master" && has_master=1
    if { [ "$has_main" -eq 1 ] && [ "$has_master" -eq 0 ] && [ "$default_branch" != "main" ]; } \
      || { [ "$has_master" -eq 1 ] && [ "$has_main" -eq 0 ] && [ "$default_branch" != "master" ]; } \
      || { [ "$has_main" -eq 1 ] && [ "$has_master" -eq 1 ] && [ "$default_branch" != "main" ] && [ "$default_branch" != "master" ]; }; then
      echo "❌ $(msg "pre-push: remote '${remote}' has detached HEAD and contains main/master; refusing non-matching workflow.defaultBranch '${default_branch}'" "pre-push：远端 ${remote} HEAD 未绑定符号引用但已存在 main/master，拒绝将不匹配的 ${default_branch} 作为默认分支")" >&2
      exit 1
    fi
  fi
elif [ -z "$default_branch" ]; then
  default_branch="$(resolve_default_branch)"
fi

DEFAULT_BRANCH="$default_branch"
export DEFAULT_BRANCH

remote_is_empty=0
if [ -z "$remote_heads" ]; then
  remote_is_empty=1
  export BASE_REF="$remote/$DEFAULT_BRANCH"
elif remote_has_branch "$DEFAULT_BRANCH"; then
  fetch_url="$(git remote get-url "$remote" 2>/dev/null || true)"
  if [ -n "$fetch_url" ] && [ "$fetch_url" = "$remote_url" ]; then
    git fetch --quiet "$remote" "$DEFAULT_BRANCH" || {
      echo "❌ $(msg "pre-push: failed to fetch ${remote}/${DEFAULT_BRANCH}; refusing to classify against stale baseline" "pre-push：无法 fetch ${remote}/${DEFAULT_BRANCH}，拒绝在过期基线上判级")" >&2
      exit 1
    }
    export BASE_REF="$remote/$DEFAULT_BRANCH"
  else
    git fetch --quiet "$remote_url" "$DEFAULT_BRANCH" || {
      echo "❌ $(msg "pre-push: failed to fetch ${DEFAULT_BRANCH} from push URL of remote '${remote}'" "pre-push：无法从远端 ${remote} 的实际推送地址获取 ${DEFAULT_BRANCH} 基线")" >&2
      exit 1
    }
    export BASE_REF="$(git rev-parse FETCH_HEAD)"
  fi
else
  echo "❌ $(msg "pre-push: remote '${remote}' has branches but lacks default branch '${DEFAULT_BRANCH}'" "pre-push：远端 ${remote} 已有其他分支但缺少默认分支 ${DEFAULT_BRANCH}，请核对 DEFAULT_BRANCH 配置或先初始化主干")" >&2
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
      echo "❌ $(msg "pre-push: empty remote '${remote}' has no default branch '${DEFAULT_BRANCH}' yet; push '${DEFAULT_BRANCH}' first to initialize baseline" "pre-push：全新空远端 ${remote} 尚无默认分支 ${DEFAULT_BRANCH}，请先推送初始化 ${DEFAULT_BRANCH} 基线")" >&2
      exit 1
    fi
    if [ "$local_sha" != "$head_sha" ] || [ -n "$(git status --porcelain)" ]; then
      echo "❌ $(msg "Commit ${local_sha:0:8} is not current HEAD or working tree is dirty (including untracked files); checkout HEAD cleanly before pushing" "待推提交 ${local_sha:0:8} 不是当前 HEAD 或工作区不干净（含未跟踪文件）：请切到该分支并保持工作区干净后推送")" >&2
      exit 1
    fi
    echo "🔍 $(msg "pre-push: initializing empty remote default branch ${DEFAULT_BRANCH} (${local_sha:0:8}); running make verify" "pre-push：首次初始化空远端主干 ${DEFAULT_BRANCH}（${local_sha:0:8}），执行 make verify")"
    verify_needed=1
    continue
  fi

  if [ "$_remote_sha" != "$zero" ] && ! git merge-base --is-ancestor "$_remote_sha" "$local_sha" 2>/dev/null; then
    echo "❌ $(msg "Non-fast-forward push (force/rewind) blocked: remote ${remote_ref#refs/heads/} (${_remote_sha:0:8}) is not an ancestor of ${local_sha:0:8}" "非快进推送（含强推/回退）被禁止：${remote_ref#refs/heads/} 远端 ${_remote_sha:0:8} 不是待推提交的祖先")" >&2
    exit 1
  fi

  risk_out="$(scripts/workflow/risk.sh --head "$local_sha")"
  risk="${risk_out%%$'\n'*}"
  echo "🔍 $(msg "pre-push: ${local_sha:0:8} -> ${remote_ref#refs/heads/}, risk=${risk}" "pre-push：${local_sha:0:8} → ${remote_ref#refs/heads/}，风险 ${risk}")"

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
      || ! printf '%s\n' "$line1" | grep -qE "$VALID_EXECUTORS_RE"; then
      echo "❌ $(msg "Missing valid passing review record for ${local_sha:0:8}: run 'make review' first (${record})" "缺少提交 ${local_sha:0:8} 的有效审核通过记录：先运行 make review（或由 agy 独立复核写入 ${record}）")" >&2
      exit 1
    fi
    echo "   $(msg "Review record:" "审核记录：") $line1"
  fi

  if [ "$risk" != none ]; then
    if [ "$local_sha" != "$head_sha" ] || [ -n "$(git status --porcelain)" ]; then
      echo "❌ $(msg "Commit ${local_sha:0:8} is not current HEAD or working tree is dirty (including untracked files); checkout HEAD cleanly before pushing" "待推提交 ${local_sha:0:8} 不是当前 HEAD 或工作区不干净（含未跟踪文件）：请切到该分支并保持工作区干净后推送")" >&2
      exit 1
    fi
    verify_needed=1
  fi
done <<< "$push_refs"

[ "$verify_needed" = 1 ] && make verify
exit 0
