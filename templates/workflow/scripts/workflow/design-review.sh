#!/usr/bin/env bash
# 异构设计方案审核：Codex → Claude Code 回退链，结果写入 .review/design-<key>.md。
# 防护机制：输入体积硬拦截（默认 ≤120 行且 ≤6144 字节）、同方案原子互斥锁与轮次硬熔断（默认 2 轮）、
#           未改重跑拦截、第 2 轮自动 diff 增量复审（强制 low）、调用台账 .review/usage.log。
# 用法：
#   scripts/workflow/design-review.sh <设计审核单.md> [--slug <标识>] [--mode <arch|audit>]
#   --mode audit                   切换为「专项功能/全站 UI 审核方案」查漏模式（默认 arch 审架构设计）
#   DESIGN_EFFORT=medium ...       高危域（资金/权限/破坏性迁移/并发一致性）首轮升为 medium
#   CLAUDE_REVIEW_MODEL=sonnet ... Claude 回退模型（默认 sonnet，防默认配置误烧高价模型）
#   ALLOW_LARGE_DESIGN=1 ...       破例放行超过 120 行 / 6KB 的输入
#   FULL_REVIEW=1 ...              第 2 轮强制全量重审而非增量复审
#   FORCE=1 ...                    内容未变也强制重审
#   FORCE_REVIEW_LIMIT=1 ...       人工破例放行超过 MAX_DESIGN_ROUNDS（默认 2）轮
set -euo pipefail

GATES_LANG="${GATES_LANG:-en}"
msg() { [ "$GATES_LANG" = "zh" ] && printf '%s' "$2" || printf '%s' "$1"; }

digest_arg=""
slug_arg=""
review_mode="arch"
while [ $# -gt 0 ]; do
  case "$1" in
    --slug)
      [ $# -ge 2 ] && [ -n "$2" ] && [[ "$2" != -* ]] || { echo "❌ $(msg "--slug requires a value" "--slug 需要参数")" >&2; exit 1; }
      slug_arg="$2"
      shift 2
      ;;
    --mode)
      [ $# -ge 2 ] && [ -n "$2" ] && [[ "$2" != -* ]] || { echo "❌ $(msg "--mode requires a value (arch or audit)" "--mode 需要参数（arch 或 audit）")" >&2; exit 1; }
      case "$2" in
        arch|audit) review_mode="$2" ;;
        *) echo "❌ $(msg "--mode only supports arch or audit (got: $2)" "--mode 仅支持 arch 或 audit（当前：$2）")" >&2; exit 1 ;;
      esac
      shift 2
      ;;
    -h|--help)
      sed -n '2,13s/^# \{0,1\}//p' "$0"
      exit 0
      ;;
    -*)
      echo "❌ $(msg "Unknown argument: $1" "未知参数：$1")" >&2
      exit 1
      ;;
    *)
      [ -z "$digest_arg" ] || { echo "❌ $(msg "Only one design digest file allowed (extra: $1)" "只能指定一个设计审核单文件（多余参数：$1）")" >&2; exit 1; }
      digest_arg="$1"
      shift
      ;;
  esac
done

if [ -z "$digest_arg" ]; then
  echo "❌ $(msg "Usage: scripts/workflow/design-review.sh <digest.md> [--slug <id>] [--mode <arch|audit>]" "用法：scripts/workflow/design-review.sh <设计审核单.md> [--slug <标识>] [--mode <arch|audit>]")" >&2
  exit 1
fi

abs_path() {
  local p="$1"
  if [ -d "$p" ]; then
    (cd "$p" && pwd)
  else
    local d b
    d="$(dirname "$p")"
    b="$(basename "$p")"
    [ -d "$d" ] || return 1
    printf '%s/%s\n' "$(cd "$d" && pwd)" "$b"
  fi
}

digest_file="$(abs_path "$digest_arg" 2>/dev/null || true)"
if [ -z "$digest_file" ] || [ ! -f "$digest_file" ]; then
  echo "❌ $(msg "Design digest file not found: ${digest_arg}" "设计审核单不存在：${digest_arg}")" >&2
  exit 1
fi

if repo_top="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  cd "$repo_top"
fi

max_rounds="${MAX_DESIGN_ROUNDS:-2}"
max_lines="${MAX_DESIGN_LINES:-120}"
max_bytes="${MAX_DESIGN_BYTES:-6144}"

hash_str() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  else
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  fi
}

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

# 生成无碰撞稳定标识：当含非 ASCII（如纯中文文件名）时自动附加原串哈希后缀，避免退化撞车
stable_key() {
  local raw="$1" ascii short_h
  ascii="$(printf '%s' "$raw" | LC_ALL=C tr -c 'A-Za-z0-9._-' '_' | sed -E 's/_+/_/g; s/^_+//; s/_+$//')"
  if [ "$ascii" = "$raw" ] && [ -n "$ascii" ]; then
    printf '%s' "$ascii"
  else
    short_h="$(hash_str "$raw")"
    short_h="${short_h:0:8}"
    if [ -n "$ascii" ]; then
      printf '%s_%s' "$ascii" "$short_h"
    else
      printf 'plan_%s' "$short_h"
    fi
  fi
}

branch="$(git symbolic-ref --short HEAD 2>/dev/null || echo workspace)"
branch_key="$(stable_key "$branch")"
if [ -n "$slug_arg" ]; then
  slug_key="$(stable_key "$slug_arg")"
else
  base_name="$(basename "$digest_file")"
  base_name="${base_name%.*}"
  slug_key="$(stable_key "$base_name")"
fi
if [ "$review_mode" = "audit" ]; then
  # stable_key collapses consecutive underscores to one; double-underscore guarantees zero collision with any arch slug
  state_key="${branch_key}__audit__${slug_key}"
  log_type="audit-plan"
else
  state_key="${branch_key}__${slug_key}"
  log_type="design"
fi

mkdir -p .review
out=".review/design-${state_key}.md"
state_file=".review/.design-state-${state_key}"
prev_snapshot=".review/.design-prev-${state_key}.md"
lock_dir=".review/.design-lock-${state_key}"
usage_log=".review/usage.log"

# 原子互斥锁：防并发执行突破轮次上限或写乱快照（获锁后立即注册清理 trap，防 mktemp 失败残留死锁）
if ! mkdir "$lock_dir" 2>/dev/null; then
  echo "❌ $(msg "Design plan '${slug_key}' is already under review in another process (lock: ${lock_dir}); concurrent runs are blocked" "设计方案 ${slug_key} 正在另一进程中审核（锁：${lock_dir}），禁止并发重跑")" >&2
  exit 1
fi
tmp=""
stdin_tmp=""
reviewed_copy=""
cleanup_design_review() {
  rm -rf "$lock_dir"
  [ -n "${tmp:-}" ] && rm -f "$tmp"
  [ -n "${stdin_tmp:-}" ] && rm -f "$stdin_tmp"
  [ -n "${reviewed_copy:-}" ] && rm -f "$reviewed_copy"
  return 0
}
trap cleanup_design_review EXIT

tmp="$(mktemp)"
stdin_tmp="$(mktemp)"
reviewed_copy="$(mktemp)"
cp "$digest_file" "$reviewed_copy"

lines="$(awk 'END{print NR+0}' "$reviewed_copy")"
bytes="$(wc -c < "$reviewed_copy" | tr -d ' ')"

if [ "$bytes" -eq 0 ]; then
  echo "❌ $(msg "Design digest is empty: ${digest_arg}" "设计审核单为空：${digest_arg}")" >&2
  exit 1
fi

# 1. 输入体积硬拦截（防直接喂入整份长方案）
if [ "${ALLOW_LARGE_DESIGN:-0}" != 1 ] && { [ "$lines" -gt "$max_lines" ] || [ "$bytes" -gt "$max_bytes" ]; }; then
  echo "❌ $(msg "Design digest exceeds size cap (${lines} lines / ${bytes} bytes > cap ${max_lines} lines / ${max_bytes} bytes); blocked to protect quota." "设计审核单超限（${lines} 行 / ${bytes} 字节 > 上限 ${max_lines} 行 / ${max_bytes} 字节），已拦截以防烧干额度。")" >&2
  echo "   $(msg "Distill to <=${max_lines} lines (<=${max_bytes} bytes), or pass ALLOW_LARGE_DESIGN=1 explicitly." "请先提炼 ≤${max_lines} 行（≤${max_bytes} 字节）《设计审核单》，确需破例请显式执行 ALLOW_LARGE_DESIGN=1")" >&2
  exit 7
fi

digest_sha="$(hash_file "$reviewed_copy")"

rounds=0
last_sha=""
if [ -f "$state_file" ]; then
  rounds="$(sed -n '1p' "$state_file" 2>/dev/null || echo 0)"
  last_sha="$(sed -n '2p' "$state_file" 2>/dev/null || true)"
  case "$rounds" in ''|*[!0-9]*) rounds=0 ;; esac
fi

# 2. 内容未变时的幂等复用（三行严格核验）与空转拦截
if [ "${FORCE:-0}" != 1 ] && [ "${FORCE_REVIEW_LIMIT:-0}" != 1 ] && [ -n "$last_sha" ] && [ "$last_sha" = "$digest_sha" ] && [ -f "$out" ]; then
  rec_exec="$(sed -n '1p' "$out" 2>/dev/null || true)"
  rec_sha="$(sed -n '2p' "$out" 2>/dev/null || true)"
  prev_verdict="$(sed -n '4p' "$out" 2>/dev/null || true)"
  if { [ "$rec_sha" = "摘要指纹：${digest_sha}" ] || [ "$rec_sha" = "Digest SHA: ${digest_sha}" ]; } \
    && printf '%s\n' "$rec_exec" | grep -qE '^(审核执行方：|Executor: )(Codex|Claude Code（Codex 回退）|Claude Code \(Codex fallback\)|agy 独立复核（均异常）|Independent review \(both failed\))$' \
    && { [ "$prev_verdict" = "结论：通过" ] || [ "$prev_verdict" = "Verdict: PASS" ]; }; then
    echo "✓ $(msg "Design digest ${digest_sha:0:8} unchanged with passing review (${out}); skipping." "设计审核单 ${digest_sha:0:8} 未变动且已有通过记录（${out}），跳过重复调用")"
    exit 0
  elif { [ "$rec_sha" = "摘要指纹：${digest_sha}" ] || [ "$rec_sha" = "Digest SHA: ${digest_sha}" ]; } && { [ "$prev_verdict" = "结论：阻塞" ] || [ "$prev_verdict" = "Verdict: BLOCK" ]; }; then
    echo "❌ $(msg "Design digest unchanged since blocking review ${digest_sha:0:8}; update the file first (or pass FORCE=1)." "设计审核单内容未修改（与上轮阻塞版本 ${digest_sha:0:8} 一致），拒绝空转烧额度：请先将阻断项改入方案再复审（强制重审传 FORCE=1）")" >&2
    exit 1
  fi
fi

# 3. 同方案轮次硬熔断（默认上限 2 轮，超限严格交用户裁决）
if [ "$rounds" -ge "$max_rounds" ] && [ "${FORCE_REVIEW_LIMIT:-0}" != 1 ]; then
  echo "❌ $(msg "Design review cap reached for '${slug_key}' (${rounds}/${max_rounds} rounds); refusing further Codex/Claude calls." "已达设计方案 ${slug_key} 审核上限（${rounds}/${max_rounds} 轮），拒绝继续调用 Codex/Claude。")" >&2
  echo "   $(msg "Escalate to the user (do not retry or forge PASS; pass FORCE_REVIEW_LIMIT=1 manually to override)." "按宪法规定超限须交用户裁决（严禁自动重试或伪造通过记录；确需人工破例请显式执行 FORCE_REVIEW_LIMIT=1）")" >&2
  exit 6
fi

repo_name="$(basename "$(pwd)")"
rules="$(cat .workflow/review-rules.txt 2>/dev/null || echo '遵循项目 AGENTS.md 安全、权限、并发一致性与数据完整性护栏。')"

# 4. 判定首轮全量 vs 第 2 轮增量复审（基于真实文件快照 diff，严格检查退出码）
mode="full"
effort="${DESIGN_EFFORT:-low}"
if [ "$rounds" -ge 1 ] && [ "${FULL_REVIEW:-0}" != 1 ] && [ "${FORCE:-0}" != 1 ] && [ -f "$out" ] && [ -f "$prev_snapshot" ]; then
  diff_rc=0
  git diff --no-index --unified=3 -- "$prev_snapshot" "$reviewed_copy" > "$stdin_tmp" || diff_rc=$?
  if [ "$diff_rc" -gt 1 ]; then
    echo "❌ $(msg "Failed to compute incremental diff for design digest (exit=${diff_rc})" "生成设计审核单增量 diff 失败（exit=${diff_rc}）")" >&2
    exit 2
  fi
  send_lines="$(awk 'END{print NR+0}' "$stdin_tmp")"
  send_bytes="$(wc -c < "$stdin_tmp" | tr -d ' ')"
  if [ "$diff_rc" -eq 0 ] || [ "$send_bytes" -eq 0 ]; then
    echo "❌ $(msg "Design digest has no diff from previous snapshot; apply fixes first" "设计审核单与上轮快照无实质差异，请先将阻断项改入方案再复审")" >&2
    exit 1
  fi
  if [ "${ALLOW_LARGE_DESIGN:-0}" != 1 ] && { [ "$send_lines" -gt "$max_lines" ] || [ "$send_bytes" -gt "$max_bytes" ]; }; then
    echo "❌ $(msg "Incremental diff exceeds cap (${send_lines} lines / ${send_bytes} bytes > ${max_lines} lines / ${max_bytes} bytes); trim edits or pass ALLOW_LARGE_DESIGN=1" "增量复审 diff 超限（${send_lines} 行 / ${send_bytes} 字节 > 上限 ${max_lines} 行 / ${max_bytes} 字节），请精简修订内容或传 ALLOW_LARGE_DESIGN=1")" >&2
    exit 7
  fi
  mode="incr"
  effort="${DESIGN_EFFORT_INCR:-low}"
  prev_findings="$(awk 'found{sub(/^> /,""); print} /^---$/{found=1}' "$out" | head -n 25)"
else
  cp "$reviewed_copy" "$stdin_tmp"
  send_lines="$lines"
  send_bytes="$bytes"
fi

if [ "$GATES_LANG" = "zh" ]; then
  if [ "$review_mode" = "audit" ]; then
    role_full="只读测试与验收方案审核官"
    role_incr="只读测试与验收方案复审官"
    doc_title="《专项审核/巡检方案单》"
    verdict_rule="严格判级：仅核心逆向/异常状态流转漏测、角色权限/跨租户隔离负向验证缺失、资金/账务/库存缺少底层库表对账恒等式断言（仅看前端或接口 200 假绿）、并发/幂等边界漏测，或全站 UI 专项体检漏掉关键动态弹窗/抽屉/报错挤压/极限数据态可判「结论：阻塞」；一般用例补充、文案或排版微调一律标为「建议」且第一行仍输出「结论：通过」。"
  else
    role_full="只读架构审核官"
    role_incr="只读架构复审官"
    doc_title="《设计审核单》"
    verdict_rule="严格判级：仅架构边界断裂、资金/账务/库存不一致、权限绕过、接口契约破坏、死锁/竞态或不可回滚破坏性迁移可判「结论：阻塞」；代码风格、命名或细节优化一律标为「建议」且第一行仍输出「结论：通过」。若某跨函数调用链在摘要中未证实是否存在锁/事务冲突，须明确指出待核实假设。"
  fi
  if [ "$mode" = "incr" ]; then
    prompt="你是${role_incr}。当前为 ${repo_name} ${doc_title}（${slug_key}）第 $((rounds + 1))/${max_rounds} 轮增量复审，stdin 为审核单针对上轮阻断项的真实 unified diff。
上轮审核意见：
${prev_findings}
项目要点：${rules}
要求：禁止执行命令或读取仓库文件，不读 skill。仅核验上轮阻断项是否已闭合且本次修订未引入新矛盾，严禁对未改部分追加新阻塞。${verdict_rule}
输出 ≤12 行，第一行必须严格为「结论：通过」或「结论：阻塞」，其后逐条列出核验结果。"
  else
    prompt="你是${role_full}。审核 stdin 中 ${repo_name} 的${doc_title}（${slug_key}）。
项目要点：${rules}
要求：所有必要上下文已内联在 stdin，禁止执行命令或读取仓库文件，不读 skill。${verdict_rule}
输出 ≤15 行，第一行必须严格为「结论：通过」或「结论：阻塞」，其后逐条列出问题（标明阻断/建议）。"
  fi
else
  if [ "$review_mode" = "audit" ]; then
    role_full="read-only QA & audit-plan reviewer"
    role_incr="read-only QA & audit-plan re-reviewer"
    doc_title="audit/inspection plan digest"
    verdict_rule="Strict verdict: only missing reverse/error state transitions, missing negative RBAC/tenant-isolation tests, missing underlying DB/ledger invariant assertions for money/inventory (relying solely on HTTP 200 or UI), missing concurrency/idempotency edge cases, or missing critical dynamic modal/drawer/error/extreme-data states in full-site UI audits warrant 'VERDICT: BLOCK'; minor case additions or wording polish are suggestions and line 1 MUST be 'VERDICT: PASS'."
  else
    role_full="read-only architecture reviewer"
    role_incr="read-only architecture re-reviewer"
    doc_title="design digest"
    verdict_rule="Strict verdict: only broken architecture boundaries, money/ledger/inventory inconsistencies, auth bypasses, broken contracts, deadlocks/races, or irreversible migrations warrant 'VERDICT: BLOCK'; style/naming polish are suggestions and line 1 MUST be 'VERDICT: PASS'."
  fi
  if [ "$mode" = "incr" ]; then
    prompt="You are a ${role_incr}. Round $((rounds + 1))/${max_rounds} incremental review of the ${doc_title} for ${repo_name} (${slug_key}); stdin is the unified diff of the digest.
Previous findings:
${prev_findings}
Project rules: ${rules}
Do not run commands, read repo files, or read skills. Verify only whether prior blockers are closed without new contradictions. ${verdict_rule}
Output <=12 lines; line 1 MUST be strictly 'VERDICT: PASS' or 'VERDICT: BLOCK'."
  else
    prompt="You are a ${role_full}. Review the ${doc_title} for ${repo_name} (${slug_key}) on stdin.
Project rules: ${rules}
Do not run commands, read repo files, or read skills. ${verdict_rule}
Output <=15 lines; line 1 MUST be strictly 'VERDICT: PASS' or 'VERDICT: BLOCK', followed by findings (blocker/suggestion)."
  fi
fi

rm -f "$out"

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
echo "🔍 $(msg "Starting design review round ${next_round}/${max_rounds} (plan: ${slug_key}, mode: ${mode}, input: ${send_lines} lines / ${send_bytes} bytes, effort: ${effort})" "开始设计审核第 ${next_round}/${max_rounds} 轮（方案：${slug_key}，模式：${mode}，输入：${send_lines} 行 / ${send_bytes} 字节，强度：${effort}）")"

claude_model="${CLAUDE_REVIEW_MODEL:-sonnet}"
executor=""; verdict=""
if codex exec -s read-only --ephemeral --ignore-user-config \
    -c model_reasoning_effort="$effort" "$prompt" < "$stdin_tmp" > "$tmp" 2>/dev/null; then
  verdict="$(parse_verdict)"; [ -n "$verdict" ] && executor="Codex"
fi
if [ -z "$executor" ] && claude -p --safe-mode --model "$claude_model" --tools "" --effort "$effort" \
    --no-session-persistence "$prompt" < "$stdin_tmp" > "$tmp" 2>/dev/null; then
  verdict="$(parse_verdict)"; [ -n "$verdict" ] && executor="$(msg "Claude Code (Codex fallback)" "Claude Code（Codex 回退）")"
fi

# 只要实际发起了模型调用即累加轮次并记账，防止异常重试死循环
printf '%s\n%s\n' "$next_round" "$digest_sha" > "$state_file"
ts="$(date '+%Y-%m-%dT%H:%M:%S')"
printf '%s | type=%s | branch=%s | slug=%s | round=%s/%s | mode=%s | sha=%s | lines=%s | bytes=%s | effort=%s | exec=%s | verdict=%s\n' \
  "$ts" "$log_type" "$branch" "$slug_key" "$next_round" "$max_rounds" "$mode" "${digest_sha:0:8}" "$send_lines" "$send_bytes" "$effort" "${executor:-FAILED}" "${verdict:-NONE}" \
  >> "$usage_log"

if [ -z "$executor" ]; then
  echo "❌ $(msg "Both Codex and Claude Code failed or returned no valid verdict. Perform an independent review against .workflow/review-rules.txt first; write ${out} (line 1: 'Executor: Independent review (both failed)', line 2: 'Digest SHA: ${digest_sha}', line 4: 'Verdict: PASS' ONLY if zero blockers exist, otherwise 'Verdict: BLOCK')." "Codex 与 Claude Code 均异常或未给出有效结论：请按 .workflow/review-rules.txt 逐项独立复核后再写入 ${out}（首行：审核执行方：agy 独立复核（均异常），第 2 行：摘要指纹：${digest_sha}；仅确认无阻断项时第 4 行写「结论：通过」，否则写「结论：阻塞」）")" >&2
  exit 3
fi

cp "$reviewed_copy" "$prev_snapshot"

if [ "$GATES_LANG" = "zh" ]; then
  {
    echo "审核执行方：${executor}"
    echo "摘要指纹：${digest_sha}"
    echo "方案标识：${slug_key}（第 ${next_round}/${max_rounds} 轮，模式：${mode}，强度：${effort}）"
    echo "结论：${verdict}"
    echo
    echo "---"
    sed 's/^/> /' "$tmp"
  } > "$out"
else
  {
    echo "Executor: ${executor}"
    echo "Digest SHA: ${digest_sha}"
    echo "Plan: ${slug_key} (round ${next_round}/${max_rounds}, mode: ${mode}, effort: ${effort})"
    echo "Verdict: ${verdict}"
    echo
    echo "---"
    sed 's/^/> /' "$tmp"
  } > "$out"
fi

cat "$out"
case "$verdict" in
  通过|PASS) exit 0 ;;
  *) echo; echo "❌ $(msg "Design review blocked (round ${next_round}/${max_rounds}): update ${digest_arg} and re-run" "设计审核阻塞（第 ${next_round}/${max_rounds} 轮）：请将阻断项改入 ${digest_arg} 后重跑复审")" >&2; exit 5 ;;
esac
