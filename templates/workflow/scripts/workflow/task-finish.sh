#!/usr/bin/env bash
# Safe post-merge cleanup: verify 7 preconditions -> clean worktree & branch -> fast-forward default branch.
# Usage: scripts/workflow/task-finish.sh <branch>
set -euo pipefail
GATES_LANG="${GATES_LANG:-en}"
msg() { [ "$GATES_LANG" = "zh" ] && printf '%s' "$2" || printf '%s' "$1"; }

branch="${1:?$(msg "Usage: scripts/workflow/task-finish.sh <branch>" "用法：scripts/workflow/task-finish.sh <branch>")}"
root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
cd "$root"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh
stop() { echo "⛔ $(msg "Cleanup aborted (workspace preserved): $*" "停止收尾，保留现场：$*")" >&2; exit 1; }

git fetch origin --prune

pr_info="$(gh pr view "$branch" --json number,state,baseRefName,headRefOid -q '[.number, .state, .baseRefName, .headRefOid] | @tsv' 2>/dev/null || true)"
IFS=$'\t' read -r pr_number state base_ref pr_head <<< "$pr_info"
[ "$state" = MERGED ] || stop "$(msg "PR state for '$branch' is '${state:-not found}', expected MERGED" "分支 $branch 的 PR 状态为「${state:-未找到}」，不是 MERGED")"
[ "$base_ref" = "$DEFAULT_BRANCH" ] || stop "$(msg "PR target for '$branch' is '$base_ref', expected '$DEFAULT_BRANCH'" "分支 $branch 合并目标为「$base_ref」，不是 $DEFAULT_BRANCH")"

wt="$(git worktree list --porcelain | awk -v b="refs/heads/$branch" '/^worktree /{sub(/^worktree /,""); p=$0} $0=="branch "b{print p}')"
if [ -n "$wt" ]; then
  [ -z "$(git -C "$wt" status --porcelain)" ] || stop "$(msg "Worktree '$wt' has uncommitted changes" "worktree $wt 存在未提交改动")"
fi

[ "$(git rev-parse "$branch")" = "$pr_head" ] || stop "$(msg "Local branch '$branch' does not match merged PR HEAD ${pr_head:0:8}" "本地分支与 PR 最终提交 ${pr_head:0:8} 不一致")"
remote_head() { git ls-remote origin "refs/heads/$branch" | cut -f1; }
remote_sha="$(remote_head)"
if [ -n "$remote_sha" ]; then
  [ "$remote_sha" = "$pr_head" ] || stop "$(msg "Remote branch moved to ${remote_sha:0:8}, diverging from merged PR HEAD ${pr_head:0:8}" "远端分支已移动到 ${remote_sha:0:8}，与已合并 PR 最终提交不一致")"
fi

deps="$(gh pr list --base "$branch" --state open --json number -q 'length')"
[ "$deps" = 0 ] || stop "$(msg "$deps open PR(s) still target '$branch' as base" "仍有 $deps 个开放 PR 以 $branch 为基线")"

current="$(git branch --show-current)"
[ -z "$(git status --porcelain)" ] || stop "$(msg "Main checkout (on '${current}') has uncommitted/untracked changes" "主仓（当前分支 ${current}）存在未提交或未跟踪改动，停止收尾")"
git merge-base --is-ancestor "$DEFAULT_BRANCH" "origin/$DEFAULT_BRANCH" 2>/dev/null || stop "$(msg "Local '$DEFAULT_BRANCH' diverged from 'origin/$DEFAULT_BRANCH'; cannot fast-forward" "本地 $DEFAULT_BRANCH 与 origin/$DEFAULT_BRANCH 分叉，无法快进")"

if [ -z "$remote_sha" ] && ! git merge-base --is-ancestor "$branch" "origin/$DEFAULT_BRANCH" 2>/dev/null; then
  stop "$(msg "Remote branch already deleted and '$branch' is not an ancestor of 'origin/$DEFAULT_BRANCH' (e.g. squash-merged); verify manually before deleting" "远端分支已删且 $branch 非 origin/$DEFAULT_BRANCH 祖先，git branch -d 无法安全删除，请核对后手工处理")"
fi

[ "$current" != "$DEFAULT_BRANCH" ] && git checkout "$DEFAULT_BRANCH"
git pull --ff-only || stop "$(msg "Fast-forward pull on '$DEFAULT_BRANCH' failed" "$DEFAULT_BRANCH 快进失败")"
if [ -n "$remote_sha" ]; then
  git push --force-with-lease="refs/heads/$branch:$pr_head" origin ":refs/heads/$branch" \
    || stop "$(msg "Remote branch changed concurrently; preserved local & remote state" "远端分支已变化，保留本地现场与远端分支")"
  [ -n "$wt" ] && [ "$wt" != "$root" ] && git worktree remove "$wt"
  git branch --set-upstream-to="origin/$branch" "$branch" >/dev/null 2>&1 || true
  git branch -d "$branch" || stop "$(msg "Local branch '$branch' cannot be deleted with -d (confirm manually if squash-merged)" "本地分支无法用 -d 安全删除（如 squash 合并后需人工确认）")"
else
  [ -n "$wt" ] && [ "$wt" != "$root" ] && git worktree remove "$wt"
  git branch -d "$branch" || stop "$(msg "Local branch '$branch' cannot be deleted with -d; confirm manually" "本地分支无法用 -d 安全删除，请人工确认")"
fi

if [ -x scripts/workflow/record-metrics.sh ]; then
  if [ -n "${pr_number:-}" ]; then
    scripts/workflow/record-metrics.sh "$branch" --pr "$pr_number" || echo "⚠️ $(msg "Metrics recording skipped (cleanup unaffected)" "metrics 记录跳过（不影响收尾）")"
  else
    scripts/workflow/record-metrics.sh "$branch" || echo "⚠️ $(msg "Metrics recording skipped (cleanup unaffected)" "metrics 记录跳过（不影响收尾）")"
  fi
fi

echo "✅ $(msg "Cleanup complete for '$branch'" "$branch 收尾完成")"
