#!/usr/bin/env bash
# tests/test_record_metrics.sh — Unit tests for record-metrics.sh (English & Chinese headers, flock dedup, CSV escaping)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/templates/workflow/scripts/workflow/record-metrics.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $name"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $name (expected=[$expected], actual=[$actual])" >&2
    FAIL=$((FAIL + 1))
  fi
}

MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN"
cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
if [ "${MOCK_GH_FAIL:-0}" = "1" ]; then
  exit 1
fi
if [ "${1:-}" = "api" ]; then
  endpoint="${*: -1}"
  case "$endpoint" in
    */check-runs*)
      [ "${MOCK_FIRST_CHECKS_FAIL:-0}" = "1" ] && exit 1
      if [ -n "${MOCK_FIRST_CHECKS_JSON:-}" ]; then
        printf '%s\n' "${MOCK_FIRST_CHECKS_JSON}"
      else
        printf '%s' "${MOCK_GH_JSON:-{}}" | jq -c '[{"check_runs": [(.statusCheckRollup // [])[] | {name: .name, status: (.status // .state // ""), conclusion: (.conclusion // "")}]}]'
      fi
      exit 0
      ;;
    */statuses*)
      [ "${MOCK_FIRST_STATUSES_FAIL:-0}" = "1" ] && exit 1
      if [ -n "${MOCK_FIRST_STATUSES_JSON:-}" ]; then
        printf '%s\n' "${MOCK_FIRST_STATUSES_JSON}"
      else
        printf '[[]]\n'
      fi
      exit 0
      ;;
  esac
fi
printf '%s\n' "${MOCK_GH_JSON:-}"
EOF
chmod +x "$MOCK_BIN/gh"

WORK_REPO="$TMP_DIR/repo"
mkdir -p "$WORK_REPO"
git -C "$WORK_REPO" init -q
export PATH="$MOCK_BIN:$PATH"

HEADER="merged_at,branch,pr_number,risk,review_executor,review_rounds,ci_first_pass,rework_commits,post_merge_defects"
CSV_FILE="$WORK_REPO/.workflow/metrics.csv"

echo "=== Case 1: High-risk PR (English Executor:/Risk: headers) ==="
SHA1="1111111111111111111111111111111111111111"
mkdir -p "$WORK_REPO/.review"
cat > "$WORK_REPO/.review/${SHA1}.md" <<EOF
Executor: Codex
Commit: ${SHA1}
Risk: high
Verdict: PASS

---
> VERDICT: PASS
EOF

export MOCK_GH_JSON='{
  "number": 101,
  "mergedAt": "2026-12-08T10:00:00Z",
  "headRefOid": "1111111111111111111111111111111111111111",
  "commits": [
    {"oid": "0000000000000000000000000000000000000001", "messageHeadline": "feat: add payment guard"},
    {"oid": "1111111111111111111111111111111111111111", "messageHeadline": "fix: address review comments"}
  ],
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'

export MOCK_FIRST_CHECKS_JSON='{"check_runs":[{"name":"ci","conclusion":"SUCCESS"}]}'
(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/payment-guard" --file "$CSV_FILE")
unset MOCK_FIRST_CHECKS_JSON
assert_eq "CSV file created" "yes" "$([ -f "$CSV_FILE" ] && echo yes || echo no)"
assert_eq "Total lines = 2 (header + 1)" "2" "$(wc -l < "$CSV_FILE" | tr -d ' ')"
assert_eq "Header matches" "$HEADER" "$(sed -n '1p' "$CSV_FILE")"
assert_eq "English high-risk row matches" \
  "2026-12-08T10:00:00Z,feat/payment-guard,101,high,Codex,1,true,1,0" \
  "$(sed -n '2p' "$CSV_FILE")"

echo "=== Case 2: Low-risk exempt PR (default English & GATES_LANG=zh) ==="
export MOCK_GH_JSON='{
  "number": 102,
  "mergedAt": "2026-12-08T11:00:00Z",
  "headRefOid": "2222222222222222222222222222222222222222",
  "commits": [
    {"oid": "2222222222222222222222222222222222222222", "messageHeadline": "docs: update readme"}
  ],
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'

(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "docs/readme" --file "$CSV_FILE")
assert_eq "English exempt row matches" \
  "2026-12-08T11:00:00Z,docs/readme,102,low,Exempt,0,true,0,0" \
  "$(sed -n '3p' "$CSV_FILE")"

zh_dry="$(cd "$WORK_REPO" && GATES_LANG=zh bash "$SCRIPT" "docs/readme-zh" --dry-run)"
assert_eq "Chinese exempt row matches" \
  "2026-12-08T11:00:00Z,docs/readme-zh,102,low,免审,0,true,0,0" \
  "$zh_dry"

echo "=== Case 3: Idempotent deduplication via flock ==="
(cd "$WORK_REPO" && bash "$SCRIPT" "feat/payment-guard" --pr 101 --file "$CSV_FILE")
assert_eq "Duplicate write skipped (still 3 lines)" "3" "$(wc -l < "$CSV_FILE" | tr -d ' ')"

echo "=== Case 4: Chinese review record + CSV escaping + gh failure fallback ==="
SHA4="4444444444444444444444444444444444444444"
cat > "$WORK_REPO/.review/${SHA4}.md" <<EOF
审核执行方：Codex, "strict"
提交：${SHA4}
风险：high
结论：通过
EOF
export MOCK_GH_JSON='{
  "number": 104,
  "mergedAt": "2026-12-08T13:00:00Z",
  "headRefOid": "4444444444444444444444444444444444444444",
  "commits": [],
  "statusCheckRollup": []
}'
DRY_CSV="$WORK_REPO/.workflow/dry-run.csv"
esc_out="$(cd "$WORK_REPO" && bash "$SCRIPT" "feat/csv-escape" --file "$DRY_CSV" --dry-run)"
assert_eq "Dry-run does not create file" "no" "$([ -f "$DRY_CSV" ] && echo yes || echo no)"
assert_eq "Chinese header + comma/quote CSV escaping" \
  '2026-12-08T13:00:00Z,feat/csv-escape,104,high,"Codex, ""strict""",1,N/A,0,0' \
  "$esc_out"

fail_out="$(cd "$WORK_REPO" && env -u GATES_LANG MOCK_GH_FAIL=1 bash "$SCRIPT" "feat/gh-down" --file "$DRY_CSV" --dry-run)"
assert_eq "gh failure degrades gracefully to N/A" \
  "N/A,feat/gh-down,N/A,low,Exempt,0,N/A,N/A,0" \
  "$fail_out"

echo "=== Case 5: True first-commit CI failure detection & --defects backfill ==="
export MOCK_GH_JSON='{
  "number": 105,
  "mergedAt": "2026-12-08T14:00:00Z",
  "headRefOid": "5555555555555555555555555555555555555555",
  "commits": [
    {"oid": "5555555555555555555555555555555555555550", "messageHeadline": "feat: initial broken push"},
    {"oid": "5555555555555555555555555555555555555555", "messageHeadline": "fix: review & ci fix"}
  ],
  "statusCheckRollup": [
    {"name": "ci", "conclusion": "SUCCESS"}
  ]
}'
export MOCK_FIRST_CHECKS_JSON='{
  "total_count": 1,
  "check_runs": [
    {"name": "ci", "conclusion": "FAILURE"}
  ]
}'
(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/first-ci-failed" --file "$CSV_FILE")
unset MOCK_FIRST_CHECKS_JSON
assert_eq "ci_first_pass records false when first commit failed CI despite final SUCCESS" \
  "2026-12-08T14:00:00Z,feat/first-ci-failed,105,low,Exempt,0,false,1,0" \
  "$(sed -n '4p' "$CSV_FILE")"

(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/first-ci-failed" --pr 105 --defects 2 --file "$CSV_FILE")
assert_eq "--defects updates post_merge_defects in-place without adding duplicate row" \
  "4" "$(wc -l < "$CSV_FILE" | tr -d ' ')"
assert_eq "post_merge_defects updated to 2 on PR #105" \
  "2026-12-08T14:00:00Z,feat/first-ci-failed,105,low,Exempt,0,false,1,2" \
  "$(sed -n '4p' "$CSV_FILE")"

export MOCK_GH_JSON='{
  "number": 106,
  "mergedAt": "2026-12-08T15:00:00Z",
  "headRefOid": "6666666666666666666666666666666666666666",
  "commits": [{"oid": "6666666666666666666666666666666666666666", "messageHeadline": "feat: pending check"}],
  "statusCheckRollup": [{"name": "lint", "conclusion": "SUCCESS"}, {"name": "e2e", "state": "IN_PROGRESS"}]
}'
pending_out="$(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/pending-ci" --dry-run)"
assert_eq "SUCCESS + IN_PROGRESS evaluates to N/A rather than false positive true" \
  "2026-12-08T15:00:00Z,feat/pending-ci,106,low,Exempt,0,N/A,0,0" \
  "$pending_out"

echo "=== Case 6: Single-commit rerun, Commit Statuses, check_suite isolation & fail-closed API errors ==="
export MOCK_GH_JSON='{
  "number": 107,
  "mergedAt": "2026-12-08T16:00:00Z",
  "headRefOid": "7777777777777777777777777777777777777777",
  "commits": [{"oid": "7777777777777777777777777777777777777777", "messageHeadline": "feat: single commit rerun"}],
  "statusCheckRollup": [{"name": "ci", "conclusion": "SUCCESS"}]
}'
export MOCK_FIRST_CHECKS_JSON='[{"check_runs":[{"id":10,"name":"ci","status":"completed","conclusion":"FAILURE"},{"id":20,"name":"ci","status":"completed","conclusion":"SUCCESS"}]}]'
rerun_pass_out="$(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/rerun-pass" --dry-run)"
assert_eq "Single commit failed first then passed on rerun -> ci_first_pass=false" \
  "2026-12-08T16:00:00Z,feat/rerun-pass,107,low,Exempt,0,false,0,0" \
  "$rerun_pass_out"

export MOCK_FIRST_CHECKS_JSON='[{"check_runs":[{"id":10,"name":"ci","status":"completed","conclusion":"SUCCESS"}]}]'
export MOCK_FIRST_STATUSES_JSON='[[{"id":1,"context":"deploy/preview","state":"failure"},{"id":2,"context":"deploy/preview","state":"success"}]]'
status_fail_out="$(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/status-fail" --dry-run)"
unset MOCK_FIRST_STATUSES_JSON
assert_eq "Commit Status failed first then succeeded -> ci_first_pass=false" \
  "2026-12-08T16:00:00Z,feat/status-fail,107,low,Exempt,0,false,0,0" \
  "$status_fail_out"

hist_fail_single="$(cd "$WORK_REPO" && env -u GATES_LANG MOCK_FIRST_CHECKS_FAIL=1 bash "$SCRIPT" "feat/single-hist-fail" --dry-run)"
assert_eq "History check-runs API failure returns N/A without falling back to rollup" \
  "2026-12-08T16:00:00Z,feat/single-hist-fail,107,low,Exempt,0,N/A,0,0" \
  "$hist_fail_single"

partial_api_fail="$(cd "$WORK_REPO" && env -u GATES_LANG MOCK_FIRST_STATUSES_FAIL=1 bash "$SCRIPT" "feat/statuses-api-fail" --dry-run)"
assert_eq "Statuses API failure returns N/A instead of false-positive true" \
  "2026-12-08T16:00:00Z,feat/statuses-api-fail,107,low,Exempt,0,N/A,0,0" \
  "$partial_api_fail"

export MOCK_FIRST_CHECKS_JSON='[{"check_runs":[{"id":10,"name":"build","app":{"slug":"github-actions"},"check_suite":{"id":1001},"status":"completed","conclusion":"SUCCESS"},{"id":11,"name":"build","app":{"slug":"github-actions"},"check_suite":{"id":1002},"status":"completed","conclusion":"FAILURE"}]}]'
diff_suite_same_name="$(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/diff-suite" --dry-run)"
unset MOCK_FIRST_CHECKS_JSON
assert_eq "Same job name across different check_suites evaluated independently" \
  "2026-12-08T16:00:00Z,feat/diff-suite,107,low,Exempt,0,false,0,0" \
  "$diff_suite_same_name"

chmod 0644 "$CSV_FILE"
(cd "$WORK_REPO" && env -u GATES_LANG bash "$SCRIPT" "feat/first-ci-failed" --pr 105 --defects 3 --file "$CSV_FILE")
perm_after="$(python3 -c 'import os,stat,sys; print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))' "$CSV_FILE")"
assert_eq "--defects atomic update preserves original CSV mode 0o644" "0o644" "$perm_after"

echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
