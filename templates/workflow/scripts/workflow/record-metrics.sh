#!/usr/bin/env bash
# D10 Engineering Metrics Ledger: records merged PR review & CI metrics to CSV (default .workflow/metrics.csv).
# Usage: scripts/workflow/record-metrics.sh <branch> [--pr <num>] [--file <csv-path>] [--defects <n>] [--dry-run]
set -euo pipefail

GATES_LANG="${GATES_LANG:-en}"
msg() { [ "$GATES_LANG" = "zh" ] && printf '%s' "$2" || printf '%s' "$1"; }

HEADER="merged_at,branch,pr_number,risk,review_executor,review_rounds,ci_first_pass,rework_commits,post_merge_defects"

usage() {
  echo "$(msg "Usage: scripts/workflow/record-metrics.sh <branch> [--pr <num>] [--file <csv-path>] [--defects <n>] [--dry-run]" "用法：scripts/workflow/record-metrics.sh <branch> [--pr <num>] [--file <csv-path>] [--defects <n>] [--dry-run]")" >&2
}

branch=""
pr_arg=""
csv_file=".workflow/metrics.csv"
defects_arg=""
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
    --pr)
      [ $# -ge 2 ] || { echo "❌ $(msg "--pr requires a number" "--pr 需要参数")" >&2; exit 1; }
      pr_arg="$2"
      shift 2
      ;;
    --file)
      [ $# -ge 2 ] || { echo "❌ $(msg "--file requires a path" "--file 需要参数")" >&2; exit 1; }
      csv_file="$2"
      shift 2
      ;;
    --defects)
      [ $# -ge 2 ] || { echo "❌ $(msg "--defects requires a non-negative integer" "--defects 需要非负整数")" >&2; exit 1; }
      case "$2" in ''|*[!0-9]*) echo "❌ $(msg "--defects requires a non-negative integer" "--defects 需要非负整数")" >&2; exit 1 ;; esac
      defects_arg="$2"
      shift 2
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "❌ $(msg "Unknown argument: $1" "未知参数：$1")" >&2
      usage
      exit 1
      ;;
    *)
      if [ -z "$branch" ]; then
        branch="$1"
      else
        echo "❌ $(msg "Extra argument: $1" "多余参数：$1")" >&2
        usage
        exit 1
      fi
      shift
      ;;
  esac
done

[ -n "$branch" ] || { usage; exit 1; }

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -n "$repo_root" ]; then
  cd "$repo_root"
fi

pr_target="${pr_arg:-$branch}"
pr_json=""
if command -v gh >/dev/null 2>&1; then
  pr_json="$(gh pr view "$pr_target" --json number,mergedAt,headRefOid,commits,statusCheckRollup 2>/dev/null || true)"
fi

pr_number="${pr_arg:-N/A}"
merged_at="N/A"
head_sha=""
first_oid=""
ci_first_pass="N/A"
rework_commits="N/A"
commit_oids=""

eval_rollup_json() {
  printf '%s' "$1" | jq -r '
    if type != "array" or length == 0 then
      "N/A"
    elif any(.[]; (if type == "object" then ((.conclusion // .state // "") | tostring | ascii_upcase) else "" end) as $s |
      ($s == "" or $s == "PENDING" or $s == "IN_PROGRESS" or $s == "QUEUED" or $s == "WAITING" or $s == "REQUESTED" or $s == "EXPECTED")) then
      "N/A"
    elif any(.[]; (if type == "object" then ((.conclusion // .state // "") | tostring | ascii_upcase) else "" end) as $s |
      ($s == "FAILURE" or $s == "TIMED_OUT" or $s == "CANCELLED" or $s == "ACTION_REQUIRED" or $s == "STARTUP_FAILURE" or $s == "ERROR" or $s == "STALE")) then
      "false"
    elif all(.[]; (if type == "object" then ((.conclusion // .state // "") | tostring | ascii_upcase) else "" end) as $s |
      ($s == "SUCCESS" or $s == "NEUTRAL" or $s == "SKIPPED")) then
      "true"
    else
      "N/A"
    end
  ' 2>/dev/null || echo "N/A"
}

if [ -n "$pr_json" ] && command -v jq >/dev/null 2>&1 && printf '%s' "$pr_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
  val="$(printf '%s' "$pr_json" | jq -r '.number // empty')"
  [ -n "$val" ] && pr_number="$val"

  val="$(printf '%s' "$pr_json" | jq -r '.mergedAt // empty')"
  [ -n "$val" ] && merged_at="$val"

  head_sha="$(printf '%s' "$pr_json" | jq -r '.headRefOid // empty')"
  first_oid="$(printf '%s' "$pr_json" | jq -r 'if (.commits | type) == "array" and (.commits | length) > 0 then (.commits[0].oid // empty) else empty end' 2>/dev/null || true)"

  # Query actual first-commit check-runs when PR has >1 commits; never misattribute final-commit CI to first commit
  if [ -n "$first_oid" ] && [ -n "$head_sha" ] && [ "$first_oid" != "$head_sha" ]; then
    if command -v gh >/dev/null 2>&1; then
      first_checks_json="$(gh api "repos/{owner}/{repo}/commits/${first_oid}/check-runs" 2>/dev/null || true)"
      if [ -n "$first_checks_json" ] && printf '%s' "$first_checks_json" | jq -e 'type == "object" and (.check_runs | type == "array") and (.check_runs | length > 0)' >/dev/null 2>&1; then
        ci_first_pass="$(eval_rollup_json "$(printf '%s' "$first_checks_json" | jq -c '.check_runs')")"
      fi
    fi
  else
    ci_first_pass="$(eval_rollup_json "$(printf '%s' "$pr_json" | jq -c '.statusCheckRollup // []')")"
  fi

  rework_commits="$(printf '%s' "$pr_json" | jq -r '
    if (.commits | type) != "array" then
      "N/A"
    else
      ([.commits[1:][]? | select(type == "object") | select(((.messageHeadline // "") | tostring) | test("fixup!|squash!|revert|review|返工|审核"; "i"))] | length | tostring)
    end
  ' 2>/dev/null || echo "N/A")"

  commit_oids="$(printf '%s' "$pr_json" | jq -r 'if (.commits | type) == "array" then (.commits[]? | select(type == "object") | (.oid // empty) | tostring) else empty end' 2>/dev/null || true)"
fi

if [ -z "$head_sha" ]; then
  head_sha="$(git rev-parse --verify "$branch" 2>/dev/null || true)"
fi

if [ -n "$head_sha" ] && [ -f ".review/${head_sha}.md" ]; then
  review_file=".review/${head_sha}.md"
  review_executor="$(grep -m1 -E '^(审核执行方|Executor)[：:]' "$review_file" | sed -E 's/^(审核执行方|Executor)[：:][[:space:]]*//; s/[[:space:]]+$//' || true)"
  [ -n "$review_executor" ] || review_executor="N/A"

  risk="$(grep -m1 -E '^(风险|Risk)[：:]' "$review_file" | sed -E 's/^(风险|Risk)[：:][[:space:]]*//; s/[[:space:]]+$//' || true)"
  [ -n "$risk" ] || risk="N/A"

  review_rounds=0
  unique_oids="$(printf '%s\n%s\n' "$commit_oids" "$head_sha" | awk 'NF && !seen[$0]++')"
  while IFS= read -r oid; do
    [ -n "$oid" ] || continue
    if [ -f ".review/${oid}.md" ]; then
      review_rounds=$((review_rounds + 1))
    fi
  done <<< "$unique_oids"
else
  if [ "$GATES_LANG" = "zh" ]; then
    review_executor="免审"
  else
    review_executor="Exempt"
  fi
  review_rounds="0"
  risk="low"
fi

post_merge_defects="${defects_arg:-0}"

csv_escape() {
  local val="$1"
  local q='"'
  val="${val//$'\r'/}"
  val="${val//$'\n'/ }"
  if [[ "$val" == *","* || "$val" == *"$q"* ]]; then
    val="${val//$q/$q$q}"
    printf '"%s"' "$val"
  else
    printf '%s' "$val"
  fi
}

row="$(csv_escape "$merged_at"),$(csv_escape "$branch"),$(csv_escape "$pr_number"),$(csv_escape "$risk"),$(csv_escape "$review_executor"),$(csv_escape "$review_rounds"),$(csv_escape "$ci_first_pass"),$(csv_escape "$rework_commits"),$(csv_escape "$post_merge_defects")"

if [ "$dry_run" -eq 1 ]; then
  printf '%s\n' "$row"
  exit 0
fi

mkdir -p "$(dirname "$csv_file")"
write_status="$(python3 - "$csv_file" "$HEADER" "$defects_arg" "$merged_at" "$branch" "$pr_number" "$risk" "$review_executor" "$review_rounds" "$ci_first_pass" "$rework_commits" "$post_merge_defects" <<'PY'
import csv
import fcntl
import os
import sys
import tempfile

csv_path, header, defects_override = sys.argv[1], sys.argv[2], sys.argv[3]
row = sys.argv[4:]
merged_at, branch, pr_number = row[0], row[1], row[2]

lock_path = f"{csv_path}.lock"
with open(lock_path, "w", encoding="utf-8") as lock_fp:
    fcntl.flock(lock_fp.fileno(), fcntl.LOCK_EX)
    existing_rows = []
    if os.path.exists(csv_path) and os.path.getsize(csv_path) > 0:
        with open(csv_path, "r", encoding="utf-8", newline="") as fp:
            existing_rows = list(csv.reader(fp))

    for idx, existing in enumerate(existing_rows[1:], start=1):
        if len(existing) < 3:
            continue
        matched = (pr_number and pr_number != "N/A" and existing[2] == pr_number) or (
            (not pr_number or pr_number == "N/A") and existing[1] == branch and existing[0] == merged_at
        )
        if matched:
            if defects_override != "" and len(existing) >= 9 and existing[8] != defects_override:
                existing[8] = defects_override
                csv_dir = os.path.dirname(os.path.abspath(csv_path)) or "."
                fd, tmp_path = tempfile.mkstemp(prefix=".metrics.", dir=csv_dir)
                try:
                    with os.fdopen(fd, "w", encoding="utf-8", newline="") as tfp:
                        writer = csv.writer(tfp, lineterminator="\n")
                        writer.writerows(existing_rows)
                        tfp.flush()
                        os.fsync(tfp.fileno())
                    os.replace(tmp_path, csv_path)
                except Exception:
                    if os.path.exists(tmp_path):
                        os.unlink(tmp_path)
                    raise
                print("UPDATED")
            else:
                print("DUPLICATE")
            sys.exit(0)

    need_header = not existing_rows
    with open(csv_path, "a", encoding="utf-8", newline="") as fp:
        writer = csv.writer(fp, lineterminator="\n")
        if need_header:
            writer.writerow(header.split(","))
        writer.writerow(row)
    print("WRITTEN")
PY
)"

if [ "$write_status" = "DUPLICATE" ]; then
  echo "ℹ️ $(msg "PR #${pr_number} already recorded in ${csv_file}; skipping duplicate" "PR #${pr_number} 已记录于 ${csv_file}，跳过重复写入")"
  exit 0
elif [ "$write_status" = "UPDATED" ]; then
  echo "✅ $(msg "Updated post_merge_defects=${post_merge_defects} for PR #${pr_number} in ${csv_file}" "已更新 ${csv_file} 中 PR #${pr_number} 的 post_merge_defects=${post_merge_defects}")"
  exit 0
fi
echo "✅ $(msg "Recorded metrics: ${csv_file} (PR #${pr_number})" "已记录度量：${csv_file} (PR #${pr_number})")"
