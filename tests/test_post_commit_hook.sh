#!/usr/bin/env bash
# Unit tests for hooks/post-commit and hooks/_forward_local covering:
# - Default English (GATES_LANG=en) and Chinese (GATES_LANG=zh) reminders
# - Missing / fresh (<20 min) / stale (>20 min) .ai-memory.md
# - Local $GIT_DIR/hooks/post-commit chaining + exit code preservation
# - Linked git worktree support
# - Direct (-ef) & indirect (MULTI_CLI_POST_COMMIT_ACTIVE) recursion guards
# - _forward_local passthrough across all 13 standard Git hooks
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

GLOBAL_HOOKS="${TMP_ROOT}/global-hooks"
mkdir -p "$GLOBAL_HOOKS"
cp -P "${HERE}/hooks/post-commit" "${HERE}/hooks/_forward_local" "$GLOBAL_HOOKS/"
for link in "${HERE}/hooks/"*; do
  [ -L "$link" ] && cp -P "$link" "$GLOBAL_HOOKS/"
done
chmod +x "${GLOBAL_HOOKS}/post-commit" "${GLOBAL_HOOKS}/_forward_local"
HOOK="${GLOBAL_HOOKS}/post-commit"

for required_link in pre-commit pre-push commit-msg prepare-commit-msg pre-merge-commit pre-rebase post-checkout post-merge post-rewrite applypatch-msg pre-applypatch post-applypatch pre-auto-gc sendemail-validate; do
  if [ ! -L "${HERE}/hooks/${required_link}" ] || [ ! -x "${HERE}/hooks/${required_link}" ] || [ "$(readlink "${HERE}/hooks/${required_link}")" != "_forward_local" ]; then
    echo "FAIL [invalid delivered symlink]: hooks/${required_link}" >&2
    exit 1
  fi
done

pass=0
assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass=$((pass + 1))
  else
    echo "FAIL [$label]: expected '$needle' in '$haystack'" >&2
    exit 1
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    pass=$((pass + 1))
  else
    echo "FAIL [$label]: unexpected '$needle' in '$haystack'" >&2
    exit 1
  fi
}

EXPECTED_EN='[AI-MEMORY CHECK] .ai-memory.md was not updated in this commit.'
EXPECTED_ZH='[AI-MEMORY CHECK] 本次提交未更新 .ai-memory.md。'

repo="${TMP_ROOT}/demo"
git init -q "$repo"
git -C "$repo" config user.email "test@example.com"
git -C "$repo" config user.name "Tester"
git -C "$repo" config core.hooksPath "$GLOBAL_HOOKS"

# 1. Missing .ai-memory.md -> emits English reminder by default, and Chinese when GATES_LANG=zh
echo "a" > "${repo}/a.txt"
git -C "$repo" add a.txt
out1_en="$(env -u GATES_LANG git -C "$repo" commit -m "c1" 2>&1)"
assert_contains "$out1_en" "$EXPECTED_EN" "default English reminder"

echo "a2" >> "${repo}/a.txt"
git -C "$repo" add a.txt
out1_zh="$(GATES_LANG=zh git -C "$repo" commit -m "c1-zh" 2>&1)"
assert_contains "$out1_zh" "$EXPECTED_ZH" "Chinese reminder with GATES_LANG=zh"

# 2. Fresh .ai-memory.md (< 20 min) -> silent (no reminder)
echo "## [HANDOFF] Current State" > "${repo}/.ai-memory.md"
echo "b" >> "${repo}/a.txt"
git -C "$repo" add a.txt
out2="$(git -C "$repo" commit -m "c2" 2>&1)"
assert_not_contains "$out2" "[AI-MEMORY CHECK]" "fresh .ai-memory.md"

# 3. Stale .ai-memory.md (> 20 min ago: 25 min = 1500s) -> emits reminder
stale_ts="$(python3 -c 'import time; print(time.strftime("%Y%m%d%H%M.%S", time.localtime(time.time() - 1500)))')"
touch -t "$stale_ts" "${repo}/.ai-memory.md"
echo "c" >> "${repo}/a.txt"
git -C "$repo" add a.txt
out3="$(env -u GATES_LANG git -C "$repo" commit -m "c3" 2>&1)"
assert_contains "$out3" "$EXPECTED_EN" "stale .ai-memory.md"

# 4. Chained local $GIT_DIR/hooks/post-commit runs first AND exit code propagates
cat > "${repo}/.git/hooks/post-commit" <<'EOF'
#!/usr/bin/env bash
echo "[LOCAL-HOOK-RAN]"
exit 7
EOF
chmod +x "${repo}/.git/hooks/post-commit"
set +e
out4="$(cd "$repo" && env -u GATES_LANG "$HOOK" 2>&1)"
rc4=$?
set -e
[ "$rc4" -eq 7 ] || { echo "FAIL [local hook exit code]: expected 7, got $rc4" >&2; exit 1; }
pass=$((pass + 1))
assert_contains "$(printf '%s\n' "$out4" | head -n 1)" "[LOCAL-HOOK-RAN]" "local hook ran first"
assert_contains "$out4" "$EXPECTED_EN" "reminder after local hook"

# 5. Direct self-symlink AND indirect wrapper recursion guard
ln -sfn "$HOOK" "${repo}/.git/hooks/post-commit"
out5="$(cd "$repo" && env -u GATES_LANG "$HOOK" 2>&1)"
assert_contains "$out5" "$EXPECTED_EN" "self-symlink recursion guard"

rm -f "${repo}/.git/hooks/post-commit"
cat > "${repo}/.git/hooks/post-commit" <<EOF
#!/usr/bin/env bash
echo "[WRAPPER-ONCE]"
exec "$HOOK" "\$@"
EOF
chmod +x "${repo}/.git/hooks/post-commit"
out6="$(cd "$repo" && env -u GATES_LANG "$HOOK" 2>&1)"
wrap_count="$(printf '%s\n' "$out6" | grep -c '\[WRAPPER-ONCE\]' || true)"
[ "$wrap_count" -eq 1 ] || { echo "FAIL [indirect wrapper recursion]: expected 1, got $wrap_count" >&2; exit 1; }
pass=$((pass + 1))
assert_contains "$out6" "$EXPECTED_EN" "reminder after indirect wrapper"

# 6. Linked git worktree chains common_dir/hooks/post-commit and checks worktree root .ai-memory.md
wt="${TMP_ROOT}/demo-wt"
git -C "$repo" worktree add -q -b feat/wt-test "$wt"
out7="$(cd "$wt" && env -u GATES_LANG "$HOOK" 2>&1)"
assert_contains "$out7" "[WRAPPER-ONCE]" "worktree chains common_dir hook"
assert_contains "$out7" "$EXPECTED_EN" "worktree checks its own .ai-memory.md"

# 7. _forward_local: silent exit 0 when repo has no local pre-commit
set +e
(cd "$repo" && "${GLOBAL_HOOKS}/pre-commit")
rc_no_local=$?
set -e
[ "$rc_no_local" -eq 0 ] || { echo "FAIL [_forward_local missing hook]: got $rc_no_local" >&2; exit 1; }
pass=$((pass + 1))

# 8. _forward_local: forwards pre-push stdin, $@ arguments, and non-zero exit code in worktree
cat > "${repo}/.git/hooks/pre-push" <<'EOF'
#!/usr/bin/env bash
stdin_data="$(cat)"
echo "ARGS=$1|$2 STDIN=$stdin_data"
exit 19
EOF
chmod +x "${repo}/.git/hooks/pre-push"
set +e
fwd_out="$(cd "$wt" && printf 'refs/heads/main 111 refs/heads/main 000\n' | "${GLOBAL_HOOKS}/pre-push" origin git@example.com:demo.git 2>&1)"
fwd_rc=$?
set -e
[ "$fwd_rc" -eq 19 ] || { echo "FAIL [_forward_local pre-push exit code]: got $fwd_rc" >&2; exit 1; }
pass=$((pass + 1))
assert_contains "$fwd_out" "ARGS=origin|git@example.com:demo.git STDIN=refs/heads/main 111 refs/heads/main 000" "_forward_local preserves args and stdin"

# 9. _forward_local: real git commit triggers local .git/hooks/pre-commit & commit-msg
cat > "${repo}/.git/hooks/pre-commit" <<'EOF'
#!/usr/bin/env bash
echo "[LOCAL-PRE-COMMIT-BLOCKED]" >&2
exit 1
EOF
chmod +x "${repo}/.git/hooks/pre-commit"
echo "d" >> "${repo}/a.txt"
git -C "$repo" add a.txt
set +e
blocked_out="$(git -C "$repo" commit -m "should block" 2>&1)"
blocked_rc=$?
set -e
[ "$blocked_rc" -ne 0 ] || { echo "FAIL [_forward_local pre-commit block]" >&2; exit 1; }
pass=$((pass + 1))
assert_contains "$blocked_out" "[LOCAL-PRE-COMMIT-BLOCKED]" "real git commit blocked by forwarded pre-commit"

rm -f "${repo}/.git/hooks/pre-commit"
cat > "${repo}/.git/hooks/commit-msg" <<'EOF'
#!/usr/bin/env bash
msg_body="$(cat "$1")"
echo "[COMMIT-MSG-SEEN:$msg_body]" >&2
exit 1
EOF
chmod +x "${repo}/.git/hooks/commit-msg"
set +e
cmsg_out="$(git -C "$repo" commit -m "verify-cmsg-arg" 2>&1)"
cmsg_rc=$?
set -e
[ "$cmsg_rc" -ne 0 ] || { echo "FAIL [_forward_local commit-msg block]" >&2; exit 1; }
pass=$((pass + 1))
assert_contains "$cmsg_out" "[COMMIT-MSG-SEEN:verify-cmsg-arg]" "real git commit forwarded commit-msg file arg"

echo "✅ test_post_commit_hook.sh: ${pass}/19 assertions passed"
