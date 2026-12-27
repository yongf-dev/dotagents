# shellcheck shell=bash
# 公共函数：基线计算、改动清单与子包依赖检查（由 dotagents/templates/workflow 同步）

DEFAULT_BRANCH="${DEFAULT_BRANCH:-master}"
BASE_REF="${BASE_REF:-origin/$DEFAULT_BRANCH}"
GATES_LANG="${GATES_LANG:-en}"

msg() {
  if [ "$GATES_LANG" = "zh" ]; then
    printf '%s' "$2"
  else
    printf '%s' "$1"
  fi
}

require_deps() {
  if [ ! -d "$1/node_modules/.bin" ]; then
    echo "❌ $1/ 未安装依赖：请先执行 (cd $1 && npm ci)" >&2
    return 1
  fi
}

merge_base() {
  local head="${1:-HEAD}"
  git merge-base "$BASE_REF" "$head" 2>/dev/null || {
    echo "[lib] 无法计算 $BASE_REF 与 $head 的 merge-base，请先 git fetch origin" >&2
    return 2
  }
}

# changed_files [head]：不传 head 含工作区未提交与未跟踪文件；传 head 仅已提交内容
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
