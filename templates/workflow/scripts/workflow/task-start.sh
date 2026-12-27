#!/usr/bin/env bash
# Start an isolated branch + Git worktree based on origin/<DEFAULT_BRANCH> (or --base <ref>).
# Usage: scripts/workflow/task-start.sh <name> [type] [--base <ref>]
set -euo pipefail

GATES_LANG="${GATES_LANG:-en}"
msg() { [ "$GATES_LANG" = "zh" ] && printf '%s' "$2" || printf '%s' "$1"; }

usage() {
  echo "$(msg "Usage: scripts/workflow/task-start.sh <name> [type] [--base <ref>]" "用法：scripts/workflow/task-start.sh <name> [type] [--base <ref>]")" >&2
  exit 2
}

base_ref=""
positional=()
while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || usage
      base_ref="$2"
      shift 2
      ;;
    --base=*)
      base_ref="${1#--base=}"
      [ -n "$base_ref" ] || usage
      shift
      ;;
    -h|--help)
      usage
      ;;
    -*)
      echo "❌ $(msg "Unknown argument: $1" "未知参数：$1")" >&2
      usage
      ;;
    *)
      positional+=("$1")
      shift
      ;;
  esac
done

[ "${#positional[@]}" -ge 1 ] && [ "${#positional[@]}" -le 2 ] || usage
name="${positional[0]}"
type="${positional[1]:-feat}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
# shellcheck source=scripts/workflow/lib.sh
if [ -f "$root/scripts/workflow/lib.sh" ]; then
  . "$root/scripts/workflow/lib.sh"
else
  . "$script_dir/lib.sh"
fi

base_ref="${base_ref:-origin/$DEFAULT_BRANCH}"
branch="$type/$name"
dir="$(dirname "$root")/$(basename "$root")-wt/${type}-${name}"

if git -C "$root" show-ref --verify --quiet "refs/heads/$branch"; then
  echo "❌ $(msg "Local branch '${branch}' already exists; aborted without overwriting." "本地分支 ${branch} 已存在，已中止创建（未覆盖已有分支）。")" >&2
  echo "   $(msg "Run scripts/workflow/task-list.sh to inspect active worktrees." "请运行 scripts/workflow/task-list.sh 查看活跃 worktree。")" >&2
  exit 1
fi

if [ -e "$dir" ] || [ -L "$dir" ]; then
  echo "❌ $(msg "Target path '${dir}' already exists; aborted without overwriting." "目标目录或符号链接 ${dir} 已存在，已中止创建（未覆盖已有路径）。")" >&2
  echo "   $(msg "Run scripts/workflow/task-list.sh to inspect active worktrees." "请运行 scripts/workflow/task-list.sh 查看活跃 worktree。")" >&2
  exit 1
fi

git -C "$root" fetch origin --prune
git -C "$root" worktree add -b "$branch" "$dir" "$base_ref"
git -C "$dir" branch --unset-upstream >/dev/null 2>&1 || true

echo
echo "✅ $(msg "Created worktree: ${dir} (branch ${branch}, base ${base_ref})" "已创建 worktree：${dir}（分支 ${branch}，基线 ${base_ref}）")"
echo "💡 $(msg "Tip: each worktree commits independently so parallel tasks never block each other." "提示：多任务并行时各 worktree 独立 commit，合并顺序互不阻塞。")"
