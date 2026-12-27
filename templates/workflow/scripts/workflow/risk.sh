#!/usr/bin/env bash
# 改动风险分级：输出首行为 high / low / none，其后为判定依据。
# 高危路径从 .workflow/risk-paths.txt 读取（每行一个 ERE，# 为注释）。
# 用法：scripts/workflow/risk.sh [--head <rev>]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh

head=""
if [ "${1:-}" = "--head" ]; then head="${2:?$(msg "--head requires a revision" "--head 需要提交号")}"; fi

RISK_FILE="${WORKFLOW_DIR:-.workflow}/risk-paths.txt"
[ -f "$RISK_FILE" ] || { echo "❌ $(msg "Missing $RISK_FILE" "缺少 $RISK_FILE")" >&2; exit 2; }
DOC_PATTERN='(\.md$|^docs/|^to-do/|^archive/)'
NON_PROD_PATTERN='((^|/)(tests?|__tests__|__mocks__|__snapshots__|cypress|playwright|e2e)/|(^|/)test_[^/]+\.py$|(\.|_)(test|spec)\.[A-Za-z0-9]+$|\.snap$|(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lockb?|poetry\.lock|uv\.lock|Pipfile\.lock|Cargo\.lock|go\.sum|composer\.lock)$)'

files="$(changed_files "$head")"
if [ -z "$files" ]; then echo "none"; msg "No changes" "无改动"; echo; exit 0; fi

code_files="$(printf '%s\n' "$files" | grep -Ev "$DOC_PATTERN" || true)"

# 高危路径对全部改动生效（门禁自身的 .md，如 PR 模板，也属高危）
reasons=()
while IFS= read -r pattern; do
  pattern="${pattern%%#*}"
  pattern="$(printf '%s' "$pattern" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
  [ -z "$pattern" ] && continue
  rc=0
  hit="$(printf '%s\n' "$files" | grep -E "$pattern")" || rc=$?
  [ "$rc" -le 1 ] || { echo "❌ $(msg "Invalid regex in $RISK_FILE: $pattern" "$RISK_FILE 中正则无效：$pattern")" >&2; exit 2; }
  [ -n "$hit" ] && while IFS= read -r f; do reasons+=("$(msg "high-risk path: $f" "高危路径：$f")"); done <<< "$hit"
done < "$RISK_FILE"

if [ "${#reasons[@]}" = 0 ] && [ -z "$code_files" ]; then
  echo "none"; msg "Docs only" "仅文档改动"; echo; exit 0
fi

prod_files="$(printf '%s\n' "$code_files" | grep -Ev "$NON_PROD_PATTERN" || true)"
total_code_count="$(printf '%s\n' "$code_files" | grep -c . || true)"
count="$(printf '%s\n' "$prod_files" | grep -c . || true)"
non_prod_count=$((total_code_count - count))
[ "$count" -gt 3 ] && reasons+=("$(msg "Source files changed: $count > 3" "业务代码文件数 $count > 3")")

if [ "${#reasons[@]}" -gt 0 ]; then
  echo "high"
  printf '%s\n' "${reasons[@]}" | sort -u
else
  echo "low"
  if [ "$non_prod_count" -gt 0 ]; then
    msg "Source files: ${count} <= 3 (plus ${non_prod_count} test/lock files), no high-risk paths" "业务代码文件数 ${count} ≤ 3（另含测试/锁文件 ${non_prod_count} 个），未触及高危路径"
    echo
  else
    msg "Source files: ${count} <= 3, no high-risk paths" "业务代码文件数 ${count} ≤ 3，未触及高危路径"
    echo
  fi
fi
