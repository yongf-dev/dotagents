#!/usr/bin/env bash
# Unit tests for parallel agent worktree lifecycle: task-start.sh, task-list.sh, and task-finish.sh (7 safety preconditions + main branch)
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tpl_dir="$repo_root/templates/workflow/scripts/workflow"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

PASS=0
fail() {
  echo "❌ FAIL: $*" >&2
  exit 1
}
ok() {
  PASS=$((PASS + 1))
  echo "  PASS: $1"
}

echo "=== Part 1: task-start.sh & task-list.sh on master repo ==="
git init --bare -b master "$tmp_dir/origin.git" >/dev/null 2>&1
git clone "$tmp_dir/origin.git" "$tmp_dir/repo" >/dev/null 2>&1

cd "$tmp_dir/repo"
git config user.name "Test User"
git config user.email "test@example.com"

mkdir -p scripts/workflow
cp "$tpl_dir/lib.sh" "$tpl_dir/task-start.sh" "$tpl_dir/task-list.sh" "$tpl_dir/task-finish.sh" "$tpl_dir/record-metrics.sh" scripts/workflow/
chmod +x scripts/workflow/*.sh

echo "init" > README.md
git add README.md scripts/workflow/
git commit -m "init repo" >/dev/null
git push -u origin master >/dev/null 2>&1

out_a="$(scripts/workflow/task-start.sh task-a feat)"
echo "$out_a" | grep -q "worktree" && ok "task-start.sh created feat/task-a" || fail "missing worktree confirmation: $out_a"

out_b="$(scripts/workflow/task-start.sh task-b fix)"
echo "$out_b" | grep -q "worktree" && ok "task-start.sh created fix/task-b" || fail "missing worktree confirmation: $out_b"

wt_a="$tmp_dir/repo-wt/feat-task-a"
wt_b="$tmp_dir/repo-wt/fix-task-b"

[ -d "$wt_a" ] && ok "wt_a directory exists" || fail "task-a worktree dir not created"
[ -d "$wt_b" ] && ok "wt_b directory exists" || fail "task-b worktree dir not created"
[ "$(git -C "$wt_a" branch --show-current)" = "feat/task-a" ] && ok "wt_a branch is feat/task-a" || fail "task-a branch != feat/task-a"
[ "$(git -C "$wt_b" branch --show-current)" = "fix/task-b" ] && ok "wt_b branch is fix/task-b" || fail "task-b branch != fix/task-b"

echo "keep-me" > "$wt_a/marker.txt"
git -C "$wt_a" add marker.txt
git -C "$wt_a" commit -m "add marker in task-a" >/dev/null

set +e
dup_out="$(scripts/workflow/task-start.sh task-a feat 2>&1)"
dup_rc=$?
set -e
[ "$dup_rc" -ne 0 ] && ok "duplicate task-a creation blocked" || fail "duplicate task-a creation must fail"
echo "$dup_out" | grep -q "task-list.sh" && ok "duplicate error points to task-list.sh" || fail "duplicate error missing task-list.sh"
[ "$(cat "$wt_a/marker.txt")" = "keep-me" ] && ok "existing worktree content preserved" || fail "existing task-a content overwritten"

scripts/workflow/task-start.sh task-c chore --base feat/task-a >/dev/null
wt_c="$tmp_dir/repo-wt/chore-task-c"
[ -f "$wt_c/marker.txt" ] && ok "--base feat/task-a inherited commit" || fail "--base feat/task-a did not inherit commit"

echo "uncommitted" > "$wt_b/dirty.txt"
list_out="$(scripts/workflow/task-list.sh)"

line_a="$(echo "$list_out" | grep "feat/task-a" || true)"
line_b="$(echo "$list_out" | grep "fix/task-b" || true)"
echo "$line_a" | grep -qw "clean" && echo "$line_a" | grep -q "+1/-0" && ok "task-list.sh reports feat/task-a clean +1/-0" || fail "bad line_a: $line_a"
echo "$line_b" | grep -qw "dirty" && echo "$line_b" | grep -q "+0/-0" && ok "task-list.sh reports fix/task-b dirty +0/-0" || fail "bad line_b: $line_b"

echo "=== Part 2: task-finish.sh 7 safety preconditions & happy-path cleanup on 'main' repo ==="
git init --bare -b main "$tmp_dir/main_origin.git" >/dev/null 2>&1
git clone "$tmp_dir/main_origin.git" "$tmp_dir/main_repo" >/dev/null 2>&1
cd "$tmp_dir/main_repo"
git config user.name "Main User"
git config user.email "main@example.com"
mkdir -p scripts/workflow
cp "$tpl_dir/lib.sh" "$tpl_dir/task-start.sh" "$tpl_dir/task-list.sh" "$tpl_dir/task-finish.sh" "$tpl_dir/record-metrics.sh" scripts/workflow/
chmod +x scripts/workflow/*.sh
printf '.workflow/metrics.csv*\n' > .gitignore
echo "v1" > app.txt
git add .gitignore app.txt scripts/workflow/
git commit -m "chore: init main" >/dev/null
git push -u origin main >/dev/null 2>&1

scripts/workflow/task-start.sh pay feat >/dev/null
wt_pay="$tmp_dir/main_repo-wt/feat-pay"
echo "v2" > "$wt_pay/pay.txt"
git -C "$wt_pay" add pay.txt
git -C "$wt_pay" commit -m "feat: add pay" >/dev/null
pay_sha="$(git -C "$wt_pay" rev-parse HEAD)"
git -C "$wt_pay" push -u origin feat/pay >/dev/null 2>&1

# Mock gh CLI to exercise failure preconditions and merged happy path
MOCK_BIN="$tmp_dir/mock_bin"
mkdir -p "$MOCK_BIN"
cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "pr" ] && [ "$2" = "view" ]; then
  if printf '%s ' "$@" | grep -q -- "--json number,mergedAt"; then
    printf '{"number":42,"mergedAt":"2026-12-27T00:00:00Z","headRefOid":"%s","commits":[{"oid":"%s","messageHeadline":"feat: add pay"}],"statusCheckRollup":[{"conclusion":"SUCCESS"}]}\n' "${MOCK_PR_HEAD}" "${MOCK_PR_HEAD}"
  else
    printf '42\t%s\t%s\t%s\n' "${MOCK_PR_STATE:-MERGED}" "${MOCK_PR_BASE:-main}" "${MOCK_PR_HEAD}"
  fi
  exit 0
fi
if [ "$1" = "pr" ] && [ "$2" = "list" ]; then
  printf '%s\n' "${MOCK_OPEN_DEPS:-0}"
  exit 0
fi
exit 1
EOF
chmod +x "$MOCK_BIN/gh"

# Precondition 1: PR not MERGED -> abort and preserve worktree
set +e
p1_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_STATE="OPEN" MOCK_PR_HEAD="$pay_sha" scripts/workflow/task-finish.sh feat/pay 2>&1)"
p1_rc=$?
set -e
[ "$p1_rc" -ne 0 ] && [ -d "$wt_pay" ] && ok "task-finish.sh blocks OPEN PR and preserves worktree" || fail "OPEN PR should fail: $p1_out"

# Precondition 2: PR target != DEFAULT_BRANCH (main) -> abort
set +e
p2_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_BASE="develop" MOCK_PR_HEAD="$pay_sha" scripts/workflow/task-finish.sh feat/pay 2>&1)"
p2_rc=$?
set -e
[ "$p2_rc" -ne 0 ] && ok "task-finish.sh blocks PR merged into non-default branch" || fail "wrong base should fail: $p2_out"

# Precondition 3: Dirty worktree -> abort
echo "dirty" > "$wt_pay/uncommitted.txt"
set +e
p3_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_HEAD="$pay_sha" scripts/workflow/task-finish.sh feat/pay 2>&1)"
p3_rc=$?
set -e
rm -f "$wt_pay/uncommitted.txt"
[ "$p3_rc" -ne 0 ] && ok "task-finish.sh blocks dirty linked worktree" || fail "dirty worktree should fail: $p3_out"

# Precondition 4: Dependent open PRs targeting feat/pay -> abort
set +e
p4_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_HEAD="$pay_sha" MOCK_OPEN_DEPS="2" scripts/workflow/task-finish.sh feat/pay 2>&1)"
p4_rc=$?
set -e
[ "$p4_rc" -ne 0 ] && ok "task-finish.sh blocks when dependent open PRs exist" || fail "dependent PRs should fail: $p4_out"

# Precondition 5: PR HEAD mismatch (e.g. local/remote moved after merge) -> abort
set +e
p5_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_HEAD="0000000000000000000000000000000000000000" scripts/workflow/task-finish.sh feat/pay 2>&1)"
p5_rc=$?
set -e
[ "$p5_rc" -ne 0 ] && ok "task-finish.sh blocks when PR HEAD differs from local/remote SHA" || fail "SHA mismatch should fail: $p5_out"

# Simulate GitHub merging feat/pay into origin/main, then run full happy-path task-finish.sh
git clone "$tmp_dir/main_origin.git" "$tmp_dir/merger" >/dev/null 2>&1
git -C "$tmp_dir/merger" config user.name "Merger"
git -C "$tmp_dir/merger" config user.email "merger@example.com"
git -C "$tmp_dir/merger" merge --no-ff origin/feat/pay -m "Merge PR #42" >/dev/null
git -C "$tmp_dir/merger" push origin main >/dev/null 2>&1

fin_out="$(PATH="$MOCK_BIN:$PATH" MOCK_PR_HEAD="$pay_sha" scripts/workflow/task-finish.sh feat/pay 2>&1)"
[ ! -d "$wt_pay" ] && ok "task-finish.sh removed linked worktree after merge" || fail "worktree still exists: $fin_out"
! git show-ref --verify --quiet refs/heads/feat/pay && ok "task-finish.sh deleted local branch with -d" || fail "local branch still exists"
[ -z "$(git ls-remote origin refs/heads/feat/pay)" ] && ok "task-finish.sh deleted remote branch via --force-with-lease" || fail "remote branch still exists"
[ -f "$tmp_dir/main_repo/pay.txt" ] && ok "task-finish.sh fast-forwarded main checkout" || fail "main not fast-forwarded"
[ -f "$tmp_dir/main_repo/.workflow/metrics.csv" ] && ok "task-finish.sh recorded PR #42 to metrics.csv" || fail "metrics.csv not created"

echo "✅ test_task_worktree.sh: ${PASS}/${PASS} assertions passed"
