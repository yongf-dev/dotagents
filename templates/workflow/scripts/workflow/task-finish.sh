#!/usr/bin/env bash
# 合并后收尾（全局宪法三步的脚本化）：核验前提 → 清理 worktree/分支 → 主仓切回主干并 ff-only 拉取。
# 用法：scripts/workflow/task-finish.sh <branch>
set -euo pipefail
branch="${1:?用法：scripts/workflow/task-finish.sh <branch>}"
root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
cd "$root"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh
stop() { echo "⛔ 停止收尾，保留现场：$*" >&2; exit 1; }

git fetch origin --prune

pr_info="$(gh pr view "$branch" --json number,state,baseRefName,headRefOid -q '[.number, .state, .baseRefName, .headRefOid] | @tsv' 2>/dev/null || true)"
IFS=$'\t' read -r pr_number state base_ref pr_head <<< "$pr_info"
[ "$state" = MERGED ] || stop "分支 $branch 的 PR 状态为「${state:-未找到}」，不是 MERGED"
[ "$base_ref" = "$DEFAULT_BRANCH" ] || stop "分支 $branch 合并目标为「$base_ref」，不是 $DEFAULT_BRANCH"

wt="$(git worktree list --porcelain | awk -v b="refs/heads/$branch" '/^worktree /{sub(/^worktree /,""); p=$0} $0=="branch "b{print p}')"
if [ -n "$wt" ]; then
  [ -z "$(git -C "$wt" status --porcelain)" ] || stop "worktree $wt 存在未提交改动"
fi

[ "$(git rev-parse "$branch")" = "$pr_head" ] || stop "本地分支与 PR 最终提交 ${pr_head:0:8} 不一致"
remote_head() { git ls-remote origin "refs/heads/$branch" | cut -f1; }
remote_sha="$(remote_head)"
if [ -n "$remote_sha" ]; then
  [ "$remote_sha" = "$pr_head" ] || stop "远端分支已移动到 ${remote_sha:0:8}，与已合并 PR 最终提交不一致"
fi

deps="$(gh pr list --base "$branch" --state open --json number -q 'length')"
[ "$deps" = 0 ] || stop "仍有 $deps 个开放 PR 以 $branch 为基线"

current="$(git branch --show-current)"
[ -z "$(git status --porcelain)" ] || stop "主仓（当前分支 $current）存在未提交或未跟踪改动，停止收尾"
git merge-base --is-ancestor "$DEFAULT_BRANCH" "origin/$DEFAULT_BRANCH" 2>/dev/null || stop "本地 $DEFAULT_BRANCH 与 origin/$DEFAULT_BRANCH 分叉，无法快进"

if [ -z "$remote_sha" ] && ! git merge-base --is-ancestor "$branch" "origin/$DEFAULT_BRANCH" 2>/dev/null; then
  stop "远端分支已删且 $branch 非 origin/$DEFAULT_BRANCH 祖先，git branch -d 无法安全删除，请核对后手工处理"
fi

[ "$current" != "$DEFAULT_BRANCH" ] && git checkout "$DEFAULT_BRANCH"
git pull --ff-only || stop "$DEFAULT_BRANCH 快进失败"
if [ -n "$remote_sha" ]; then
  # 先原子删除远端分支，若远端期间变动则保留本地现场与 worktree
  git push --force-with-lease="refs/heads/$branch:$pr_head" origin ":refs/heads/$branch" \
    || stop "远端分支已变化，保留本地现场与远端分支"
  [ -n "$wt" ] && [ "$wt" != "$root" ] && git worktree remove "$wt"
  git branch --set-upstream-to="origin/$branch" "$branch" >/dev/null 2>&1 || true
  git branch -d "$branch" || stop "本地分支无法用 -d 安全删除（如 squash 合并后需人工确认）"
else
  [ -n "$wt" ] && [ "$wt" != "$root" ] && git worktree remove "$wt"
  git branch -d "$branch" || stop "本地分支无法用 -d 安全删除，请人工确认"
fi

if [ -x scripts/workflow/record-metrics.sh ]; then
  if [ -n "${pr_number:-}" ]; then
    scripts/workflow/record-metrics.sh "$branch" --pr "$pr_number" || echo "⚠️ metrics 记录跳过（不影响收尾）"
  else
    scripts/workflow/record-metrics.sh "$branch" || echo "⚠️ metrics 记录跳过（不影响收尾）"
  fi
fi

echo "✅ $branch 收尾完成"
