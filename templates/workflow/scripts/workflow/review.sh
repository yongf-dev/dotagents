#!/usr/bin/env bash
# 异构代码审核：Codex → Claude Code 回退链，结果写入 .review/<HEAD>.md。
# 项目要点从 .workflow/review-rules.txt 读取。
# 防护机制：同分支轮次硬熔断（默认 3 轮）、第 2 轮起增量复审、大 diff 体积拦截、调用台账 .review/usage.log。
# 用法：
#   scripts/workflow/review.sh                     默认审核（首轮命中高危路径自动 medium、其余 low；第 2、3 轮增量默认 low，上限 3 轮）
#   FORCE=1 ...                                    low/none 风险也强制审核
#   REVIEW_EFFORT=medium ...                       显式指定首轮推理强度（增量复审可用 REVIEW_EFFORT_INCR 覆盖）
#   CLAUDE_REVIEW_MODEL=sonnet ...                 Claude 回退模型（默认 sonnet，防默认配置误烧高价模型）
#   ALLOW_LARGE_DIFF=1 ...                         放行超过 MAX_DIFF_LINES（默认 2000）行的大 diff
#   FULL_REVIEW=1 ...                              强制全量 diff 而非增量复审
#   FORCE_REVIEW_LIMIT=1 ...                       人工破例放行超过 MAX_REVIEW_ROUNDS（默认 3）轮
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/workflow/lib.sh
. scripts/workflow/lib.sh

risk_out="$(scripts/workflow/risk.sh --head HEAD)"
risk="${risk_out%%$'\n'*}"
if [ "$risk" != high ] && [ "${FORCE:-0}" != 1 ]; then
  echo "risk=${risk}: $(msg "exempt (low-risk/docs)" "免审（低风险小改/纯文档）")"
  exit 0
fi

if ! git diff --quiet HEAD; then
  echo "❌ $(msg "Uncommitted changes detected; commit before reviewing." "存在未提交改动，审核必须绑定提交：请先 commit 再审核")" >&2
  exit 1
fi

sha="$(git rev-parse HEAD)"
base="$(merge_base "$sha")"
out=".review/$sha.md"
mkdir -p .review

branch="$(git symbolic-ref --short HEAD 2>/dev/null || echo detached)"
branch_key="$(printf '%s' "$branch" | tr '/: ' '___')"
state_file=".review/.state-${branch_key}"
lock_dir=".review/.lock-${branch_key}"
usage_log=".review/usage.log"

if ! mkdir "$lock_dir" 2>/dev/null; then
  echo "❌ $(msg "Branch '${branch}' is already under review in another process (lock: ${lock_dir}); concurrent runs are blocked" "分支 ${branch} 正在另一进程中审核（锁：${lock_dir}），禁止并发重跑")" >&2
  exit 1
fi
tmp=""
diff_tmp=""
cleanup_review() {
  rm -rf "$lock_dir"
  [ -n "${tmp:-}" ] && rm -f "$tmp"
  [ -n "${diff_tmp:-}" ] && rm -f "$diff_tmp"
  return 0
}
trap cleanup_review EXIT

max_rounds="${MAX_REVIEW_ROUNDS:-3}"
max_diff_lines="${MAX_DIFF_LINES:-2000}"
claude_model="${CLAUDE_REVIEW_MODEL:-sonnet}"
repo_name="$(basename "$(pwd)")"
rules="$(cat .workflow/review-rules.txt 2>/dev/null || echo '遵循项目 AGENTS.md 安全与数据完整性护栏。')"

rounds=0
last_sha=""
if [ -f "$state_file" ]; then
  rounds="$(sed -n '1p' "$state_file" 2>/dev/null || echo 0)"
  last_sha="$(sed -n '2p' "$state_file" 2>/dev/null || true)"
  case "$rounds" in ''|*[!0-9]*) rounds=0 ;; esac
fi

# 同一提交已有通过记录时直接复用，避免重复烧额度
if [ "${FORCE:-0}" != 1 ] && [ "${FORCE_REVIEW_LIMIT:-0}" != 1 ] \
  && { [ "$(sed -n '2p' "$out" 2>/dev/null)" = "提交：$sha" ] || [ "$(sed -n '2p' "$out" 2>/dev/null)" = "Commit: $sha" ]; } \
  && { [ "$(sed -n '4p' "$out" 2>/dev/null)" = "结论：通过" ] || [ "$(sed -n '4p' "$out" 2>/dev/null)" = "Verdict: PASS" ]; }; then
  echo "✓ $(msg "Commit ${sha:0:8} already has a passing review (${out}); skipping." "提交 ${sha:0:8} 已有审核通过记录（${out}），跳过重复调用")"
  exit 0
fi

# 1. 同分支轮次硬熔断
if [ "$rounds" -ge "$max_rounds" ] && [ "${FORCE_REVIEW_LIMIT:-0}" != 1 ]; then
  echo "❌ $(msg "Review round cap reached for branch '${branch}' (${rounds}/${max_rounds}); refusing further Codex/Claude calls." "已达分支 ${branch} 审核上限（${rounds}/${max_rounds} 轮），拒绝继续调用 Codex/Claude。")" >&2
  echo "   $(msg "Do NOT retry in a loop! Escalate to the user, or pass FORCE_REVIEW_LIMIT=1 manually." "请勿自动循环重试！请交用户裁决，或由 agy 独立复核写入 ${out}；确需破例请人工执行 FORCE_REVIEW_LIMIT=1 make review")" >&2
  exit 6
fi

# 2. 判定首轮全量 vs 复审增量
mode="full"
diff_from="$base"
prev_findings=""
if [ "$rounds" -ge 1 ] && [ "${FULL_REVIEW:-0}" != 1 ] \
  && [ -n "$last_sha" ] && [ "$last_sha" != "$sha" ] \
  && git merge-base --is-ancestor "$last_sha" "$sha" 2>/dev/null \
  && [ -f ".review/${last_sha}.md" ]; then
  mode="incr"
  diff_from="$last_sha"
  prev_findings="$(awk 'found{sub(/^> /,""); print} /^---$/{found=1}' ".review/${last_sha}.md" | head -n 20)"
fi

if [ "$mode" = "incr" ]; then
  effort="${REVIEW_EFFORT_INCR:-low}"
else
  default_effort="low"
  if printf '%s\n' "$risk_out" | grep -qE '^(高危路径：|high-risk path: )'; then
    default_effort="medium"
  fi
  effort="${REVIEW_EFFORT:-$default_effort}"
fi

tmp="$(mktemp)"
diff_tmp="$(mktemp)"

git diff "$diff_from" "$sha" > "$diff_tmp"
diff_lines="$(wc -l < "$diff_tmp" | tr -d ' ')"
diff_bytes="$(wc -c < "$diff_tmp" | tr -d ' ')"

# 3. 大 diff 体积警戒
if [ "$diff_lines" -gt "$max_diff_lines" ] && [ "${ALLOW_LARGE_DIFF:-0}" != 1 ]; then
  echo "❌ $(msg "Diff too large (${diff_lines} lines > cap ${max_diff_lines}, ~${diff_bytes} bytes, mode=${mode}); blocked to protect quota." "待审 diff 过大（${diff_lines} 行 > 上限 ${max_diff_lines} 行，约 ${diff_bytes} 字节，模式：${mode}），为防单次烧干额度已拦截。")" >&2
  echo "   $(msg "Split into smaller PRs, or pass ALLOW_LARGE_DIFF=1 make review explicitly." "建议按阶段拆小 PR；确需一次性审核请显式执行 ALLOW_LARGE_DIFF=1 make review")" >&2
  exit 7
fi

# 4. 收紧阻塞门槛的 Prompt（区分首轮全量 / 增量复审）
if [ "$GATES_LANG" = "zh" ]; then
  verdict_rule="严格判级：仅安全漏洞、资金/账务/库存算错、数据丢失、接口契约破坏或确定性逻辑 Bug 可判「结论：阻塞」；防御性边界、代码风格、可维护性或命名优化一律标为「建议」且第一行仍输出「结论：通过」。"
  if [ "$mode" = "incr" ]; then
    prompt="你是只读代码复审官。当前为第 $((rounds + 1)) 轮增量复审，stdin 为 ${repo_name} 在上轮审核后的修复 diff（${diff_from:0:8} → ${sha:0:8}）。
上轮审核意见：
${prev_findings}
项目要点：${rules}
要求：仅核验上轮阻断项是否已修复且本次修复未引入新回归，严禁对未改动代码追加新的阻塞挑刺。${verdict_rule}
不读 skill，不改文件。输出 ≤15 行，第一行必须严格为「结论：通过」或「结论：阻塞」，其后列出核验结果。"
  else
    prompt="你是只读代码审核官。审核 stdin 中 ${repo_name} 的 git diff（基线 ${base:0:8} → ${sha:0:8}）。
项目要点：${rules}
${verdict_rule}
不读 skill，不改文件。输出 ≤15 行，第一行必须严格为「结论：通过」或「结论：阻塞」，
其后列出问题（file:line + 原因，标注阻断/建议），最后一行写已验证与未覆盖的回归面。"
  fi
else
  verdict_rule="Strict verdict: only security bugs, money/ledger/inventory miscalculations, data loss, broken API contracts, or deterministic logic bugs warrant 'VERDICT: BLOCK'; style, naming, or defensive polish are suggestions and line 1 MUST be 'VERDICT: PASS'."
  if [ "$mode" = "incr" ]; then
    prompt="You are a read-only code re-reviewer. Round $((rounds + 1)) incremental review; stdin is the fix diff for ${repo_name} (${diff_from:0:8} -> ${sha:0:8}).
Previous findings:
${prev_findings}
Project rules: ${rules}
Only verify whether prior blockers are fixed without regressions; do not add new blockers on untouched code. ${verdict_rule}
Do not read skills or edit files. Output <=15 lines; line 1 MUST be strictly 'VERDICT: PASS' or 'VERDICT: BLOCK'."
  else
    prompt="You are a read-only code reviewer. Review the git diff for ${repo_name} on stdin (${base:0:8} -> ${sha:0:8}).
Project rules: ${rules}
${verdict_rule}
Do not read skills or edit files. Output <=15 lines; line 1 MUST be strictly 'VERDICT: PASS' or 'VERDICT: BLOCK', followed by findings (file:line + reason, blocker/suggestion) and covered/uncovered regression scope."
  fi
fi

rm -f "$out"   # 复审开始前清除旧记录，避免两端异常时残留旧通过结论

parse_verdict() {
  local raw
  raw="$(grep -m1 -vE '^[[:space:]]*$' "$tmp" \
    | sed -nE 's/^[[:space:]*#>]*((结论[：:]|VERDICT[：:]|Verdict[：:])[[:space:]*]*)(通过|阻塞|PASS|BLOCK)[[:space:]*]*$/\3/p' || true)"
  case "$raw" in
    PASS|通过) [ "$GATES_LANG" = "zh" ] && echo "通过" || echo "PASS" ;;
    BLOCK|阻塞) [ "$GATES_LANG" = "zh" ] && echo "阻塞" || echo "BLOCK" ;;
  esac
}

next_round=$((rounds + 1))
echo "🔍 $(msg "Starting review round ${next_round}/${max_rounds} (mode: ${mode}, diff: ${diff_lines} lines / ${diff_bytes} bytes, effort: ${effort})" "开始第 ${next_round}/${max_rounds} 轮审核（模式：${mode}，diff：${diff_lines} 行 / ${diff_bytes} 字节，强度：${effort}）")"

executor=""; verdict=""
if codex exec -s read-only --ephemeral --ignore-user-config \
    -c model_reasoning_effort="$effort" "$prompt" < "$diff_tmp" > "$tmp" 2>/dev/null; then
  verdict="$(parse_verdict)"; [ -n "$verdict" ] && executor="Codex"
fi
if [ -z "$executor" ] && claude -p --safe-mode --model "$claude_model" --tools "" --effort "$effort" \
    --no-session-persistence "$prompt" < "$diff_tmp" > "$tmp" 2>/dev/null; then
  verdict="$(parse_verdict)"; [ -n "$verdict" ] && executor="$(msg "Claude Code (Codex fallback)" "Claude Code（Codex 回退）")"
fi

# 只要实际发起了模型调用即累加轮次并记账，防止异常重试死循环
printf '%s\n%s\n' "$next_round" "$sha" > "$state_file"
ts="$(date '+%Y-%m-%dT%H:%M:%S')"
printf '%s | branch=%s | round=%s/%s | mode=%s | sha=%s | lines=%s | bytes=%s | effort=%s | exec=%s | verdict=%s\n' \
  "$ts" "$branch" "$next_round" "$max_rounds" "$mode" "${sha:0:8}" "$diff_lines" "$diff_bytes" "$effort" "${executor:-FAILED}" "${verdict:-NONE}" \
  >> "$usage_log"

if [ -z "$executor" ]; then
  echo "❌ $(msg "Both Codex and Claude Code failed or returned no valid verdict. Perform a thorough independent review against .workflow/review-rules.txt first; write ${out} (line 1: 'Executor: Independent review (both failed)', line 2: 'Commit: ${sha}', line 4: 'Verdict: PASS' ONLY if zero blockers exist, otherwise 'Verdict: BLOCK')." "Codex 与 Claude Code 均异常或未给出有效结论：请由 agy 按 .workflow/review-rules.txt 逐项独立复核后再写入 ${out}（首行：审核执行方：agy 独立复核（均异常），第 2 行：提交：${sha}；仅确认无阻断项时第 4 行写「结论：通过」，否则写「结论：阻塞」）")" >&2
  exit 3
fi

if [ "$GATES_LANG" = "zh" ]; then
  {
    echo "审核执行方：$executor"
    echo "提交：$sha"
    echo "风险：$risk"
    echo "结论：$verdict"
    echo
    echo "---"
    sed 's/^/> /' "$tmp"
  } > "$out"
else
  {
    echo "Executor: $executor"
    echo "Commit: $sha"
    echo "Risk: $risk"
    echo "Verdict: $verdict"
    echo
    echo "---"
    sed 's/^/> /' "$tmp"
  } > "$out"
fi

cat "$out"
case "$verdict" in
  通过|PASS) exit 0 ;;
  *) echo; echo "❌ $(msg "Review blocked (round ${next_round}/${max_rounds}): fix and re-commit before re-reviewing" "审核阻塞（第 ${next_round}/${max_rounds} 轮）：修复后重新提交并复审")" >&2; exit 5 ;;
esac
