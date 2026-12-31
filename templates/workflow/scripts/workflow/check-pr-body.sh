#!/usr/bin/env bash
# PR 描述校验（CI）：审核执行方勾选 + 可配置的额外路径门禁（.workflow/pr-checks.conf）。
# .workflow/pr-checks.conf 格式（每行 4 列，TAB 分隔，避免与正则中的 | 冲突）：
#   路径正则<TAB>勾选前缀<TAB>跳过标记前缀<TAB>提示说明
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh

body="$(printf '%s\n' "${PR_BODY:-}" | perl -0777 -pe 's/<!--.*?-->//gs' | tr -d '\r' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
files="$(changed_files HEAD)"
risk_out="$(scripts/workflow/risk.sh --head HEAD)"
risk="${risk_out%%$'\n'*}"
fail=0
err() { echo "❌ $(msg "PR body: $*" "PR 描述：$*")" >&2; fail=1; }
checked() { grep -qE "^[[:space:]]*- \[[xX]\] $1" <<< "$body"; }

EXECUTORS=('Codex' 'Claude Code（Codex 回退）' 'Claude Code (Codex fallback)' 'agy 独立复核（均异常）' 'Independent review (both failed)' '免审（低风险小改/纯文档）' 'Exempt (low-risk/docs)')
count_executors() {
  local n=0 e
  for e in "$@"; do
    grep -qxF -- "- [x] $e" <<< "$body" && n=$((n + 1))
    grep -qxF -- "- [X] $e" <<< "$body" && n=$((n + 1))
  done
  echo "$n"
}

echo "$(msg "Risk level: " "风险等级：")$risk"

if [ "$risk" = high ]; then
  reviewed="$(count_executors "${EXECUTORS[@]:0:5}")"
  [ "$reviewed" = 1 ] || err "$(msg "risk=high requires exactly one reviewer checked (got $reviewed)" "risk=high，须且只能勾选一个审核执行方，当前勾选 $reviewed 个")"
  [ "$(count_executors "${EXECUTORS[5]}" "${EXECUTORS[6]}")" = 0 ] || err "$(msg "risk=high cannot be marked exempt" "risk=high 不能勾选「免审」")"
elif [ "$(count_executors "${EXECUTORS[@]}")" -gt 1 ]; then
  err "$(msg "Only one executor checkbox may be selected" "审核执行方只能勾选一个")"
fi

PR_CHECKS_CONF="${WORKFLOW_DIR:-.workflow}/pr-checks.conf"
if [ -f "$PR_CHECKS_CONF" ]; then
  while IFS=$'\t' read -r pat checkbox skip_prefix label; do
    pat="$(printf '%s' "${pat:-}" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -z "$pat" ] || [[ "$pat" == \#* ]] && continue
    checkbox="$(printf '%s' "$checkbox" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    skip_prefix="$(printf '%s' "$skip_prefix" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    label="$(printf '%s' "$label" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    if grep -qE "$pat" <<< "$files"; then
      checked "$checkbox" || grep -qE "\[${skip_prefix}[:：][[:space:]]*[^]]+\]" <<< "$body" \
        || err "$(msg "${label}: check '${checkbox}' or note [${skip_prefix}: reason]" "${label}，须勾选「${checkbox}」或写明 [${skip_prefix}：原因]")"
    fi
  done < "$PR_CHECKS_CONF"
fi

[ "$fail" = 0 ] && echo "✅ $(msg "PR body checks passed" "PR 描述校验通过")"
exit "$fail"
