#!/usr/bin/env bash
# Test suite for gen-dependabot.sh, init-workflow.sh integration & examples/github-workflows/dependabot-auto-merge.yml guardrails
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
GEN_SCRIPT="$ROOT_DIR/templates/workflow/scripts/workflow/gen-dependabot.sh"
INIT_SCRIPT="$ROOT_DIR/scripts/init-workflow.sh"
WORKFLOW_YML="$ROOT_DIR/examples/github-workflows/dependabot-auto-merge.yml"

TMP_BASE="$(mktemp -d)"
trap 'rm -rf "$TMP_BASE"' EXIT

pass_count=0
fail_count=0

pass() {
  pass_count=$((pass_count + 1))
  echo "  PASS: $*"
}

fail() {
  fail_count=$((fail_count + 1))
  echo "  FAIL: $*" >&2
}

assert_file_contains() {
  local file="$1" pattern="$2" desc="$3"
  if grep -qE "$pattern" "$file"; then
    pass "$desc"
  else
    fail "$desc (missing pattern: $pattern)"
  fi
}

assert_file_not_contains() {
  local file="$1" pattern="$2" desc="$3"
  if grep -qE "$pattern" "$file"; then
    fail "$desc (unexpected pattern: $pattern)"
  else
    pass "$desc"
  fi
}

assert_eco_dir() {
  local file="$1" eco="$2" dir="$3" desc="$4"
  if awk -v eco="$eco" -v dir="$dir" '
    $0 ~ "package-ecosystem: \"" eco "\"" { found_eco=1; next }
    found_eco && $0 ~ "directory: \"" dir "\"" { ok=1; exit 0 }
    found_eco { found_eco=0 }
    END { exit ok ? 0 : 1 }
  ' "$file"; then
    pass "$desc"
  else
    fail "$desc (expected ecosystem=$eco, directory=$dir)"
  fi
}

assert_entry_count() {
  local file="$1" expected="$2" desc="$3"
  local actual
  actual="$(grep -c 'package-ecosystem:' "$file" || true)"
  if [ "$actual" -eq "$expected" ]; then
    pass "$desc (count=$actual)"
  else
    fail "$desc (expected $expected, got $actual)"
  fi
}

echo "=== 1. Single-package Node repository ==="
repo1="$TMP_BASE/node-single"
mkdir -p "$repo1/.github/workflows"
echo '{"name":"single"}' > "$repo1/package.json"
bash "$GEN_SCRIPT" "$repo1" >/dev/null
yml1="$repo1/.github/dependabot.yml"
assert_entry_count "$yml1" 2 "Single Node repo generates 2 ecosystem entries"
assert_eco_dir "$yml1" "npm" "/" "Includes npm:/"
assert_eco_dir "$yml1" "github-actions" "/" "Includes github-actions:/"
assert_file_contains "$yml1" 'interval: "weekly"' "Weekly schedule"
assert_file_contains "$yml1" 'day: "monday"' "Monday trigger"
assert_file_contains "$yml1" '"minor"' "Minor grouped"
assert_file_contains "$yml1" '"patch"' "Patch grouped"

echo "=== 2. Node monorepo (server/ + web/, skipping ignored directories) ==="
repo2="$TMP_BASE/node-monorepo"
mkdir -p "$repo2/server" "$repo2/web" "$repo2/node_modules" "$repo2/dist" "$repo2/.venv" "$repo2/tests" "$repo2/.git"
echo '{"name":"server"}' > "$repo2/server/package.json"
echo '{"name":"web"}' > "$repo2/web/package.json"
echo '{"name":"ignored-nm"}' > "$repo2/node_modules/package.json"
echo '{"name":"ignored-dist"}' > "$repo2/dist/package.json"
echo '{"name":"ignored-venv"}' > "$repo2/.venv/package.json"
echo '{"name":"ignored-tests"}' > "$repo2/tests/package.json"
echo '{"name":"ignored-git"}' > "$repo2/.git/package.json"
bash "$GEN_SCRIPT" "$repo2" >/dev/null
yml2="$repo2/.github/dependabot.yml"
assert_entry_count "$yml2" 2 "Monorepo generates 2 entries"
assert_eco_dir "$yml2" "npm" "/server" "Includes npm:/server"
assert_eco_dir "$yml2" "npm" "/web" "Includes npm:/web"
assert_file_not_contains "$yml2" 'directory: "/(node_modules|dist|\.venv|tests|\.git)"' "Skips node_modules/dist/.venv/tests/.git"

echo "=== 3. Python pyproject.toml (pip vs uv.lock) + frontend/package.json ==="
repo3="$TMP_BASE/py-frontend"
mkdir -p "$repo3/frontend" "$repo3/.github/workflows"
echo '[project]' > "$repo3/pyproject.toml"
echo '{"name":"frontend"}' > "$repo3/frontend/package.json"
bash "$GEN_SCRIPT" "$repo3" >/dev/null
yml3="$repo3/.github/dependabot.yml"
assert_entry_count "$yml3" 3 "Python + Frontend generates 3 entries"
assert_eco_dir "$yml3" "pip" "/" "Uses pip:/ when uv.lock absent"
assert_eco_dir "$yml3" "npm" "/frontend" "Includes npm:/frontend"
assert_eco_dir "$yml3" "github-actions" "/" "Includes github-actions:/"

touch "$repo3/uv.lock"
bash "$GEN_SCRIPT" "$repo3" >/dev/null
assert_eco_dir "$yml3" "uv" "/" "Switches to uv:/ when uv.lock present"

echo "=== 4. Static security guardrails on dependabot-auto-merge.yml ==="
assert_file_contains "$WORKFLOW_YML" "github\.actor == 'dependabot\[bot\]'" "Restricted to dependabot[bot]"
assert_file_contains "$WORKFLOW_YML" "dependabot/fetch-metadata@v3" "Uses dependabot/fetch-metadata@v3"
assert_file_not_contains "$WORKFLOW_YML" "actions/checkout" "Never checks out untrusted PR code under pull_request_target"
assert_file_contains "$WORKFLOW_YML" "version-update:semver-minor\|version-update:semver-patch" "Allows only semver-minor / semver-patch"
assert_file_contains "$WORKFLOW_YML" "version-update:semver-major" "Explicitly rejects semver-major"
assert_file_contains "$WORKFLOW_YML" "empty dependency-names list" "Rejects empty dependency-names list"
assert_file_contains "$WORKFLOW_YML" 'event=APPROVE -f commit_id="\$HEAD_SHA"' "Binds APPROVE review to verified HEAD_SHA"
assert_file_contains "$WORKFLOW_YML" 'gh pr merge --auto --squash --match-head-commit "\$HEAD_SHA" "\$PR_URL"' "Binds squash auto-merge to verified HEAD_SHA"

blocklist_re="$(sed -n "s/.*|| '\([^']*\)'.*/\1/p" "$WORKFLOW_YML")"
for pkg in "react" "next" "express" "fastify" "@fastify/cors" "koa" "django" "sqlalchemy" "prisma" "mongoose" "vue" "pg" "psycopg2-binary"; do
  if printf '%s\n' "$pkg" | grep -iE "$blocklist_re" >/dev/null; then
    pass "Blocklist catches high-risk package: $pkg"
  else
    fail "Blocklist missed high-risk package: $pkg"
  fi
done
for pkg in "lodash" "eslint" "pytest" "zod"; do
  if printf '%s\n' "$pkg" | grep -iE "$blocklist_re" >/dev/null; then
    fail "Blocklist false-positive on routine package: $pkg"
  else
    pass "Blocklist allows routine package: $pkg"
  fi
done

echo "=== 5. init-workflow.sh integration ==="
repo4="$TMP_BASE/init-check"
mkdir -p "$repo4"
git -C "$repo4" init -q
echo '{"name":"init-demo"}' > "$repo4/package.json"
env -u GATES_LANG bash "$INIT_SCRIPT" "$repo4" >/dev/null
[ -f "$repo4/.github/dependabot.yml" ] && pass "init mode generates .github/dependabot.yml" || fail "init mode missed .github/dependabot.yml"
assert_eco_dir "$repo4/.github/dependabot.yml" "npm" "/" "init generated dependabot.yml includes npm:/"

echo "# custom-keep" >> "$repo4/.github/dependabot.yml"
env -u GATES_LANG bash "$INIT_SCRIPT" "$repo4" --sync >/dev/null
assert_file_contains "$repo4/.github/dependabot.yml" "# custom-keep" "--sync preserves customized .github/dependabot.yml"

echo ""
echo "Summary: PASS=$pass_count FAIL=$fail_count"
[ "$fail_count" -eq 0 ]
