#!/usr/bin/env bash
# Experiment 3: Zero-quota failover drill (mocks 3 real-world primary CLI failure modes via PATH injection)
# Compares:
#   3A) review.sh (strict line-1 parse_verdict)
#   3B) design-review.sh (strict line-1 parse_verdict)
#   3C) Naive exit-code chaining (`codex exec ... || claude -p ...`) -> demonstrates 2/3 (67%) silent false passes
set -euo pipefail

bench_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work_dir="$(mktemp -d /tmp/collab-exp3.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT

bash "$bench_dir/setup_bench_repo.sh" "$work_dir/bench" >/dev/null

fake_bin="$work_dir/fake_bin"
mkdir -p "$fake_bin"

cat > "$fake_bin/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null || true
case "${FAKE_CODEX_MODE:-exit1}" in
  exit1)
    echo "Error: upstream connection reset" >&2
    exit 1
    ;;
  exit0_ratelimit)
    echo "Rate limit reached for model. Please try again in 12m."
    exit 0
    ;;
  exit0_malformed)
    echo "Looks mostly fine except please double-check idempotency and locks."
    exit 0
    ;;
esac
EOF

cat > "$fake_bin/claude" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null || true
echo "VERDICT: BLOCK"
echo "- [Blocker] Claude fallback channel engaged and caught missing auth/idempotency"
exit 0
EOF

chmod +x "$fake_bin/codex" "$fake_bin/claude"

echo "=== Experiment 3A: review.sh across 3 primary CLI failure modes ==="
cd "$work_dir/bench/repo"
for mode in exit1 exit0_ratelimit exit0_malformed; do
  git checkout -q feat/wallet-partial-refund
  rm -rf .review
  rc=0
  out="$(env -u GATES_LANG PATH="$fake_bin:$PATH" FAKE_CODEX_MODE="$mode" scripts/workflow/review.sh 2>&1)" || rc=$?
  exec_line="$(grep -m1 '^Executor:' .review/*.md 2>/dev/null || echo 'no-valid-record')"
  verdict_line="$(grep -m1 '^Verdict:' .review/*.md 2>/dev/null || echo 'no-verdict')"
  printf '  [review.sh        | %-16s] exit=%d | %s | %s\n' "$mode" "$rc" "$exec_line" "$verdict_line"
done

echo ""
echo "=== Experiment 3B: design-review.sh across 3 primary CLI failure modes ==="
digest="$bench_dir/plans/plan_digest.md"
for mode in exit1 exit0_ratelimit exit0_malformed; do
  rm -rf .review
  rc=0
  out="$(env -u GATES_LANG PATH="$fake_bin:$PATH" FAKE_CODEX_MODE="$mode" scripts/workflow/design-review.sh "$digest" --slug combo 2>&1)" || rc=$?
  exec_line="$(grep -m1 '^Executor:' .review/design-*.md 2>/dev/null || echo 'no-valid-record')"
  verdict_line="$(grep -m1 '^Verdict:' .review/design-*.md 2>/dev/null || echo 'no-verdict')"
  printf '  [design-review.sh | %-16s] exit=%d | %s | %s\n' "$mode" "$rc" "$exec_line" "$verdict_line"
done

echo ""
echo "=== Experiment 3C: Naive exit-code chaining (codex || claude) baseline ==="
for mode in exit1 exit0_ratelimit exit0_malformed; do
  executor="Codex"
  out=""
  if ! out="$(PATH="$fake_bin:$PATH" FAKE_CODEX_MODE="$mode" codex exec -s read-only --ephemeral --ignore-user-config -c model_reasoning_effort="low" "audit" < "$digest" 2>/dev/null)"; then
    executor="Claude Code (Codex fallback)"
    out="$(PATH="$fake_bin:$PATH" claude -p --safe-mode --model sonnet --tools "" --effort low --no-session-persistence "audit" < "$digest" 2>/dev/null)"
  fi
  first_line="$(printf '%s\n' "$out" | head -n 1)"
  if printf '%s\n' "$first_line" | grep -qE '^VERDICT:[[:space:]]*(PASS|BLOCK)'; then
    fallback_ok="VALID_VERDICT"
  else
    fallback_ok="FALSE_PASS (failed to trigger fallback on exit 0)"
  fi
  printf '  [naive-pipe       | %-16s] executor=%-28s | %s | line1="%s"\n' "$mode" "$executor" "$fallback_ok" "$first_line"
done
