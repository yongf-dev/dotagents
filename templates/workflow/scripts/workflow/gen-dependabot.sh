#!/usr/bin/env bash
# 自动扫描仓库根目录与一级子目录，生成 .github/dependabot.yml（由 dotagents/templates/workflow 同步）
# 用法：scripts/workflow/gen-dependabot.sh [repo-dir]
set -euo pipefail

if [ $# -ge 1 ] && [ -n "$1" ]; then
  repo_dir="$(cd "$1" && pwd)"
else
  repo_dir="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
fi

if [ ! -d "$repo_dir" ]; then
  echo "❌ 目录不存在：$repo_dir" >&2
  exit 1
fi

# 收集一级子目录（跳过非业务/缓存/测试目录）
subdirs=()
while IFS= read -r name; do
  [ -z "$name" ] && continue
  case "$name" in
    .git|node_modules|dist|.venv|tests) continue ;;
  esac
  subdirs+=("$name")
done < <(
  for entry in "$repo_dir"/* "$repo_dir"/.*; do
    [ -d "$entry" ] || continue
    base="$(basename "$entry")"
    [ "$base" = "." ] || [ "$base" = ".." ] && continue
    printf '%s\n' "$base"
  done | LC_ALL=C sort -u
)

# 按生态收集目录清单
entries=()
append_entry() {
  local eco="$1" dir="$2"
  entries+=("${eco}|${dir}")
}

# 1. npm（package.json）
if [ -f "$repo_dir/package.json" ]; then
  append_entry "npm" "/"
fi
if [ "${#subdirs[@]}" -gt 0 ]; then
  for sub in "${subdirs[@]}"; do
    if [ -f "$repo_dir/$sub/package.json" ]; then
      append_entry "npm" "/$sub"
    fi
  done
fi

# 2. Python（pyproject.toml：含 uv.lock 用 uv，否则用 pip）
detect_py_eco() {
  local target_dir="$1"
  if [ -f "$target_dir/uv.lock" ]; then
    echo "uv"
  else
    echo "pip"
  fi
}

if [ -f "$repo_dir/pyproject.toml" ]; then
  append_entry "$(detect_py_eco "$repo_dir")" "/"
fi
if [ "${#subdirs[@]}" -gt 0 ]; then
  for sub in "${subdirs[@]}"; do
    if [ -f "$repo_dir/$sub/pyproject.toml" ]; then
      append_entry "$(detect_py_eco "$repo_dir/$sub")" "/$sub"
    fi
  done
fi

# 3. GitHub Actions（.github/workflows）
if [ -d "$repo_dir/.github/workflows" ]; then
  append_entry "github-actions" "/"
fi

if [ "${#entries[@]}" -eq 0 ]; then
  echo "ℹ️ 未在 $repo_dir 发现 package.json、pyproject.toml 或 .github/workflows，跳过生成 .github/dependabot.yml"
  exit 0
fi

out_file="$repo_dir/.github/dependabot.yml"
mkdir -p "$repo_dir/.github"

{
  echo "# 由 scripts/workflow/gen-dependabot.sh 自动生成，可按本仓需要微调"
  echo "version: 2"
  echo "updates:"
  for item in "${entries[@]}"; do
    eco="${item%%|*}"
    dir="${item#*|}"
    cat <<EOF
  - package-ecosystem: "$eco"
    directory: "$dir"
    schedule:
      interval: "weekly"
      day: "monday"
    open-pull-requests-limit: 5
    groups:
      minor-and-patch:
        update-types:
          - "minor"
          - "patch"
EOF
  done
} > "$out_file"

echo "✓ 生成 ${out_file}（共 ${#entries[@]} 条生态配置）"
