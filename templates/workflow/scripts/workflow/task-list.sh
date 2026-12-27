#!/usr/bin/env bash
# 列出当前仓库所有活跃 worktree 的路径、分支、工作区状态与相对主干的领先/落后提交数。
# 用法：scripts/workflow/task-list.sh
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
# shellcheck source=scripts/workflow/lib.sh
if [ -f "$root/scripts/workflow/lib.sh" ]; then
  . "$root/scripts/workflow/lib.sh"
else
  . "$script_dir/lib.sh"
fi

base="origin/$DEFAULT_BRANCH"
has_base=0
if git -C "$root" rev-parse --verify --quiet "$base" >/dev/null; then
  has_base=1
fi

paths=("PATH")
branches=("BRANCH")
statuses=("STATUS")
aheads=("AHEAD/BEHIND")

wt_path=""
wt_branch=""
wt_bare=0
wt_detached=0

flush_entry() {
  [ -n "$wt_path" ] || return 0

  local branch_label status_label ab_label behind ahead
  if [ "$wt_bare" -eq 1 ]; then
    branch_label="(bare)"
    status_label="bare"
    ab_label="-"
  else
    if [ -n "$wt_branch" ]; then
      branch_label="$wt_branch"
    elif [ "$wt_detached" -eq 1 ]; then
      branch_label="(detached)"
    else
      branch_label="(unknown)"
    fi

    if [ ! -d "$wt_path" ]; then
      status_label="missing"
      ab_label="-"
    else
      local st_out
      if ! st_out="$(git -C "$wt_path" status --porcelain 2>/dev/null)"; then
        status_label="error"
      elif [ -z "$st_out" ]; then
        status_label="clean"
      else
        status_label="dirty"
      fi

      if [ "$has_base" -eq 1 ]; then
        if read -r behind ahead < <(git -C "$wt_path" rev-list --left-right --count "${base}...HEAD" 2>/dev/null); then
          ab_label="+${ahead}/-${behind}"
        else
          ab_label="N/A"
        fi
      else
        ab_label="N/A"
      fi
    fi
  fi

  paths+=("$wt_path")
  branches+=("$branch_label")
  statuses+=("$status_label")
  aheads+=("$ab_label")

  wt_path=""
  wt_branch=""
  wt_bare=0
  wt_detached=0
}

while IFS= read -r line || [ -n "$line" ]; do
  if [ -z "$line" ]; then
    flush_entry
    continue
  fi
  case "$line" in
    worktree\ *)
      wt_path="${line#worktree }"
      ;;
    branch\ *)
      wt_branch="${line#branch refs/heads/}"
      ;;
    detached)
      wt_detached=1
      ;;
    bare)
      wt_bare=1
      ;;
  esac
done < <(git -C "$root" worktree list --porcelain)
flush_entry

max_p=0
max_b=0
max_s=0
for i in "${!paths[@]}"; do
  [ "${#paths[$i]}" -gt "$max_p" ] && max_p="${#paths[$i]}"
  [ "${#branches[$i]}" -gt "$max_b" ] && max_b="${#branches[$i]}"
  [ "${#statuses[$i]}" -gt "$max_s" ] && max_s="${#statuses[$i]}"
done

for i in "${!paths[@]}"; do
  printf "%-${max_p}s  %-${max_b}s  %-${max_s}s  %s\n" \
    "${paths[$i]}" "${branches[$i]}" "${statuses[$i]}" "${aheads[$i]}"
done
