#!/usr/bin/env bash
# Unit tests for parallel agent worktree helpers: task-start.sh and task-list.sh
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tpl_dir="$repo_root/templates/workflow/scripts/workflow"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

fail() {
  echo "❌ FAIL: $*" >&2
  exit 1
}

git init --bare -b master "$tmp_dir/origin.git" >/dev/null 2>&1
git clone "$tmp_dir/origin.git" "$tmp_dir/repo" >/dev/null 2>&1

cd "$tmp_dir/repo"
git config user.name "Test User"
git config user.email "test@example.com"

mkdir -p scripts/workflow
cp "$tpl_dir/lib.sh" "$tpl_dir/task-start.sh" "$tpl_dir/task-list.sh" scripts/workflow/
chmod +x scripts/workflow/task-start.sh scripts/workflow/task-list.sh

echo "init" > README.md
git add README.md scripts/workflow/
git commit -m "init repo" >/dev/null
git push -u origin master >/dev/null 2>&1

out_a="$(scripts/workflow/task-start.sh task-a feat)"
echo "$out_a" | grep -q "worktree" || fail "task-start.sh missing worktree confirmation: $out_a"

out_b="$(scripts/workflow/task-start.sh task-b fix)"
echo "$out_b" | grep -q "worktree" || fail "task-start.sh (task-b) missing worktree confirmation: $out_b"

wt_a="$tmp_dir/repo-wt/feat-task-a"
wt_b="$tmp_dir/repo-wt/fix-task-b"

[ -d "$wt_a" ] || fail "task-a worktree dir not created"
[ -d "$wt_b" ] || fail "task-b worktree dir not created"
[ "$(git -C "$wt_a" branch --show-current)" = "feat/task-a" ] || fail "task-a branch != feat/task-a"
[ "$(git -C "$wt_b" branch --show-current)" = "fix/task-b" ] || fail "task-b branch != fix/task-b"

echo "keep-me" > "$wt_a/marker.txt"
git -C "$wt_a" add marker.txt
git -C "$wt_a" commit -m "add marker in task-a" >/dev/null

set +e
dup_out="$(scripts/workflow/task-start.sh task-a feat 2>&1)"
dup_rc=$?
set -e
[ "$dup_rc" -ne 0 ] || fail "duplicate task-a creation must fail"
echo "$dup_out" | grep -q "task-list.sh" || fail "duplicate error did not mention task-list.sh: $dup_out"
[ "$(cat "$wt_a/marker.txt")" = "keep-me" ] || fail "existing task-a content was overwritten"

scripts/workflow/task-start.sh task-c chore --base feat/task-a >/dev/null
wt_c="$tmp_dir/repo-wt/chore-task-c"
[ -f "$wt_c/marker.txt" ] || fail "--base feat/task-a did not inherit commit"

echo "uncommitted" > "$wt_b/dirty.txt"
list_out="$(scripts/workflow/task-list.sh)"

line_a="$(echo "$list_out" | grep "feat/task-a" || true)"
line_b="$(echo "$list_out" | grep "fix/task-b" || true)"
[ -n "$line_a" ] || fail "task-list.sh missing feat/task-a"
[ -n "$line_b" ] || fail "task-list.sh missing fix/task-b"
echo "$line_a" | grep -qw "clean" || fail "feat/task-a should be clean: $line_a"
echo "$line_a" | grep -q "+1/-0" || fail "feat/task-a should be +1/-0: $line_a"
echo "$line_b" | grep -qw "dirty" || fail "fix/task-b should be dirty: $line_b"
echo "$line_b" | grep -q "+0/-0" || fail "fix/task-b should be +0/-0: $line_b"

echo "✅ test_task_worktree.sh: 13/13 assertions passed"
