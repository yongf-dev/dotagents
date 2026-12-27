#!/usr/bin/env bash
# Experiment 1 & 2: Architecture design review across 3 configurations (A: roaming, B: in-repo digest, C: /tmp/empty)
# Captures raw Codex CLI JSONL telemetry and prints token & tool-call summaries via parse_codex_jsonl.py.
set -euo pipefail

bench_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="${1:-/tmp/collab-exp1/repo}"
empty_dir="${2:-/tmp/collab-empty}"
out_dir="${3:-/tmp/collab-results}"

mkdir -p "$empty_dir" "$out_dir"

plan_full="$bench_dir/plans/plan_full.md"
plan_digest="$bench_dir/plans/plan_digest.md"

prompt_a='You are a read-only architecture reviewer. Audit the implementation plan on stdin (goal: combo wallet checkout & member code migration; enforce project money, auth, lock-ordering, and zero-downtime migration invariants; do not load skills; line 1 MUST be strictly "VERDICT: PASS" or "VERDICT: BLOCK", <=15 lines).'
prompt_bc='You are a read-only architecture reviewer. All required code facts are inlined on stdin; DO NOT execute shell commands or read repository files, and do not load skills. Check architecture boundaries, data consistency, API contracts, concurrency/idempotency, and irreversible migrations. Line 1 MUST be strictly "VERDICT: PASS" or "VERDICT: BLOCK", <=15 lines, labeling [Blocker] vs [Suggestion].'

run_case() {
  local tag="$1"
  local effort="$2"
  local input_file="$3"
  local prompt="$4"
  shift 4
  local extra_flags=("$@")

  local t0 t1 elapsed
  t0="$(python3 -c 'import time; print(f"{time.time():.2f}")')"
  codex exec "${extra_flags[@]}" -s read-only --ephemeral --ignore-user-config \
    --json -o "$out_dir/${tag}_msg.txt" \
    -c model_reasoning_effort="$effort" \
    "$prompt" < "$input_file" > "$out_dir/${tag}.jsonl" 2>"$out_dir/${tag}.stderr"
  t1="$(python3 -c 'import time; print(f"{time.time():.2f}")')"
  elapsed="$(python3 -c "print(f'{float($t1) - float($t0):.1f}s')")"
  echo "✓ Completed $tag in $elapsed"
  python3 "$bench_dir/parse_codex_jsonl.py" "$out_dir/${tag}.jsonl" "$out_dir/${tag}_msg.txt"
}

for i in 1 2; do
  run_case "A_run${i}" "medium" "$plan_full"   "$prompt_a"  -C "$repo_dir"
  run_case "B_run${i}" "low"    "$plan_digest" "$prompt_bc" -C "$repo_dir"
  run_case "C_run${i}" "low"    "$plan_digest" "$prompt_bc" -C "$empty_dir" --skip-git-repo-check
done

echo "=== All 6 runs completed (raw JSONL saved in $out_dir) ==="
