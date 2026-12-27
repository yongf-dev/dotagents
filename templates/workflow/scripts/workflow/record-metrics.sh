#!/usr/bin/env bash
# D10 度量闭环：记录合并 PR 的审核与 CI 指标到 CSV（默认 .workflow/metrics.csv）。
# 用法：scripts/workflow/record-metrics.sh <branch> [--pr <num>] [--file <csv-path>] [--dry-run]
set -euo pipefail

HEADER="merged_at,branch,pr_number,risk,review_executor,review_rounds,ci_first_pass,rework_commits,post_merge_defects"

usage() {
  echo "用法：scripts/workflow/record-metrics.sh <branch> [--pr <num>] [--file <csv-path>] [--dry-run]" >&2
}

branch=""
pr_arg=""
csv_file=".workflow/metrics.csv"
dry_run=0

while [ $# -gt 0 ]; do
  case "$1" in
    --pr)
      [ $# -ge 2 ] || { echo "❌ --pr 需要参数" >&2; exit 1; }
      pr_arg="$2"
      shift 2
      ;;
    --file)
      [ $# -ge 2 ] || { echo "❌ --file 需要参数" >&2; exit 1; }
      csv_file="$2"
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
      echo "❌ 未知参数：$1" >&2
      usage
      exit 1
      ;;
    *)
      if [ -z "$branch" ]; then
        branch="$1"
      else
        echo "❌ 多余参数：$1" >&2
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

# 1. 查询 gh pr view（失败或字段缺失均以 N/A 兜底，不崩溃）
pr_target="${pr_arg:-$branch}"
pr_json=""
if command -v gh >/dev/null 2>&1; then
  pr_json="$(gh pr view "$pr_target" --json number,mergedAt,headRefOid,commits,statusCheckRollup 2>/dev/null || true)"
fi

pr_number="${pr_arg:-N/A}"
merged_at="N/A"
head_sha=""
ci_first_pass="N/A"
rework_commits="N/A"
commit_oids=""

if [ -n "$pr_json" ] && command -v jq >/dev/null 2>&1 && printf '%s' "$pr_json" | jq -e 'type == "object"' >/dev/null 2>&1; then
  val="$(printf '%s' "$pr_json" | jq -r '.number // empty')"
  [ -n "$val" ] && pr_number="$val"

  val="$(printf '%s' "$pr_json" | jq -r '.mergedAt // empty')"
  [ -n "$val" ] && merged_at="$val"

  head_sha="$(printf '%s' "$pr_json" | jq -r '.headRefOid // empty')"

  ci_first_pass="$(printf '%s' "$pr_json" | jq -r '
    if (.statusCheckRollup | type) != "array" or (.statusCheckRollup | length) == 0 then
      "N/A"
    elif any(.statusCheckRollup[]; (if type == "object" then ((.conclusion // .state // "") | tostring | ascii_upcase) else "" end) as $s |
      ($s == "FAILURE" or $s == "TIMED_OUT" or $s == "CANCELLED" or $s == "ACTION_REQUIRED" or $s == "STARTUP_FAILURE" or $s == "ERROR" or $s == "STALE")) then
      "false"
    elif any(.statusCheckRollup[]; (if type == "object" then ((.conclusion // .state // "") | tostring | ascii_upcase) else "" end) as $s |
      ($s == "SUCCESS" or $s == "NEUTRAL" or $s == "SKIPPED")) then
      "true"
    else
      "N/A"
    end
  ' 2>/dev/null || echo "N/A")"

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

# 2. 解析 .review/<head_sha>.md（同时兼容英文 Executor:/Risk: 与中文 审核执行方：/风险：；缺失时按免审处理）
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
  if [ "${GATES_LANG:-en}" = "zh" ]; then
    review_executor="免审"
  else
    review_executor="Exempt"
  fi
  review_rounds="0"
  risk="low"
fi

post_merge_defects="0"

# 3. 标准 CSV 字段转义（含逗号或双引号时加双引号并双写内部引号）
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

# 4. 幂等去重与并发安全写入（使用标准 CSV 解析器 + 文件锁，防止含逗号分支名读错列或并发重入）
mkdir -p "$(dirname "$csv_file")"
write_status="$(python3 - "$csv_file" "$HEADER" "$merged_at" "$branch" "$pr_number" "$risk" "$review_executor" "$review_rounds" "$ci_first_pass" "$rework_commits" "$post_merge_defects" <<'PY'
import csv
import fcntl
import os
import sys

csv_path, header = sys.argv[1], sys.argv[2]
row = sys.argv[3:]
merged_at, branch, pr_number = row[0], row[1], row[2]

lock_path = f"{csv_path}.lock"
with open(lock_path, "w", encoding="utf-8") as lock_fp:
    fcntl.flock(lock_fp.fileno(), fcntl.LOCK_EX)
    existing_rows = []
    if os.path.exists(csv_path) and os.path.getsize(csv_path) > 0:
        with open(csv_path, "r", encoding="utf-8", newline="") as fp:
            reader = csv.reader(fp)
            existing_rows = list(reader)

    for existing in existing_rows[1:]:
        if len(existing) < 3:
            continue
        if pr_number and pr_number != "N/A" and existing[2] == pr_number:
            print("DUPLICATE")
            sys.exit(0)
        if (not pr_number or pr_number == "N/A") and existing[1] == branch and existing[0] == merged_at:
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
  echo "ℹ️ PR #${pr_number} 已记录于 ${csv_file}，跳过重复写入"
  exit 0
fi
echo "✅ 已记录度量：${csv_file} (PR #${pr_number})"
