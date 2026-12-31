# shellcheck shell=bash
# Shared helpers: default-branch detection, merge-base, changed-file listing, bilingual output
# Synced from dotagents/templates/workflow

GATES_LANG="${GATES_LANG:-en}"

msg() {
  if [ "$GATES_LANG" = "zh" ]; then
    printf '%s' "$2"
  else
    printf '%s' "$1"
  fi
}

resolve_default_branch() {
  if [ -n "${DEFAULT_BRANCH:-}" ]; then
    printf '%s' "$DEFAULT_BRANCH"
    return 0
  fi
  local cfg sym
  cfg="$(git config --local --get workflow.defaultBranch 2>/dev/null || true)"
  if [ -n "$cfg" ]; then
    printf '%s' "$cfg"
    return 0
  fi
  sym="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$sym" ] && [ "${sym#origin/}" != "$sym" ]; then
    printf '%s' "${sym#origin/}"
    return 0
  fi
  local has_remote_main=0 has_remote_master=0
  git show-ref --verify --quiet refs/remotes/origin/main 2>/dev/null && has_remote_main=1
  git show-ref --verify --quiet refs/remotes/origin/master 2>/dev/null && has_remote_master=1
  if [ "$has_remote_main" -eq 1 ] && [ "$has_remote_master" -eq 0 ]; then
    printf 'main'
    return 0
  fi
  if [ "$has_remote_master" -eq 1 ] && [ "$has_remote_main" -eq 0 ]; then
    printf 'master'
    return 0
  fi
  if git show-ref --verify --quiet refs/heads/main 2>/dev/null \
    && ! git show-ref --verify --quiet refs/heads/master 2>/dev/null; then
    printf 'main'
    return 0
  fi
  printf 'master'
}

DEFAULT_BRANCH="$(resolve_default_branch)"
BASE_REF="${BASE_REF:-origin/$DEFAULT_BRANCH}"

VALID_EXECUTORS_RE='^(审核执行方：|Executor: )(Codex|Claude Code（Codex 回退）|Claude Code \(Codex fallback\)|agy 独立复核（均异常）|Independent review \(both failed\))$'

require_deps() {
  if [ ! -d "$1/node_modules/.bin" ]; then
    echo "❌ $(msg "$1/ missing dependencies: run (cd $1 && npm ci) first" "$1/ 未安装依赖：请先执行 (cd $1 && npm ci)")" >&2
    return 1
  fi
}

merge_base() {
  local head="${1:-HEAD}"
  git merge-base "$BASE_REF" "$head" 2>/dev/null || {
    echo "[lib] $(msg "Cannot compute merge-base between $BASE_REF and $head; run 'git fetch origin' first" "无法计算 $BASE_REF 与 $head 的 merge-base，请先 git fetch origin")" >&2
    return 2
  }
}

# changed_files [head]: without head includes uncommitted & untracked files; with head only committed changes
changed_files() {
  local head="${1:-}" base
  if [ -n "$head" ]; then
    base="$(merge_base "$head")" || return $?
    git -c core.quotepath=false diff --no-renames --name-only "$base" "$head"
  else
    base="$(merge_base)" || return $?
    {
      git -c core.quotepath=false diff --no-renames --name-only "$base"
      git -c core.quotepath=false ls-files --others --exclude-standard
    } | sort -u
  fi
}
