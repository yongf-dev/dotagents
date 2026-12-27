#!/usr/bin/env bash
# Bootstrap or sync standard multi-CLI engineering gates (make verify/risk/review + hooks + PR Checklist).
# Usage:
#   /path/to/dotagents/scripts/init-workflow.sh <repo-dir>          First-time setup (backs up pre-existing files, keeps existing hooks chained)
#   /path/to/dotagents/scripts/init-workflow.sh <repo-dir> --sync   Upgrade shared workflow scripts only (never touches repo config or hooks)
set -euo pipefail

GATES_LANG="${GATES_LANG:-en}"
msg() { [ "$GATES_LANG" = "zh" ] && printf '%s' "$2" || printf '%s' "$1"; }

repo="${1:?$(msg "Usage: init-workflow.sh <repo-dir> [--sync]" "用法：init-workflow.sh <repo-dir> [--sync]")}"
mode="${2:-init}"
here="$(cd "$(dirname "$0")/.." && pwd)"
tpl="$here/templates/workflow"
stamp="$(date +%Y%m%d-%H%M%S)"
backup_dir=".workflow/backups/$stamp"

[ -e "$repo/.git" ] || { echo "❌ $(msg "$repo is not a Git repository" "$repo 不是 Git 仓库")" >&2; exit 1; }
cd "$repo"

backup_if_diff() {
  local src="$1" dest="$2"
  [ "$mode" != "--sync" ] || return 0
  if [ -e "$dest" ] && ! cmp -s "$src" "$dest"; then
    mkdir -p "$backup_dir/$(dirname "$dest")"
    cp -p "$dest" "$backup_dir/$dest"
    echo "📦 $(msg "Backed up existing $dest -> $backup_dir/$dest" "已备份原有 $dest -> $backup_dir/$dest")"
  fi
}

# 1. Sync shared gate scripts & PR checklist workflow (single source of truth: templates/workflow/)
mkdir -p scripts/workflow .github/workflows .workflow
for f in "$tpl/scripts/workflow/"*.sh; do
  base="$(basename "$f")"
  backup_if_diff "$f" "scripts/workflow/$base"
  cp "$f" "scripts/workflow/$base"
done
chmod +x scripts/workflow/*.sh
backup_if_diff "$tpl/.github/workflows/pr-checklist.yml" ".github/workflows/pr-checklist.yml"
cp "$tpl/.github/workflows/pr-checklist.yml" .github/workflows/pr-checklist.yml
echo "✓ $(msg "Synced scripts/workflow/*.sh & .github/workflows/pr-checklist.yml" "已同步 scripts/workflow/*.sh 与 .github/workflows/pr-checklist.yml")"

link_post_commit_hook() {
  local hook_src="$here/hooks/post-commit" cfg_hp="" dest=""
  [ -x "$hook_src" ] || return 0
  cfg_hp="$(git config --local --get core.hooksPath || true)"
  if [ -n "$cfg_hp" ] && [ -d "$cfg_hp" ]; then
    dest="${cfg_hp%/}/post-commit"
  elif [ -d .husky ]; then
    dest=".husky/post-commit"
  elif [ -d .githooks ]; then
    dest=".githooks/post-commit"
  else
    return 0
  fi
  if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
    ln -s "$hook_src" "$dest"
    echo "✓ $(msg "Linked $dest -> $hook_src" "已链接 $dest -> $hook_src")"
  elif [ -L "$dest" ] && [ ! -e "$dest" ]; then
    ln -sfn "$hook_src" "$dest"
    echo "✓ $(msg "Repaired broken symlink $dest -> $hook_src" "已修复失效软链 $dest -> $hook_src")"
  fi
}

if [ "$mode" = --sync ]; then
  link_post_commit_hook
  echo "✅ $(msg "Sync complete (.workflow/, Makefile, and existing hooks untouched)" "同步完成（未改动 .workflow/、Makefile、原有 hooks）")"
  exit 0
fi

# 2. Ensure .gitignore excludes local gate state & per-repo shared memory
touch .gitignore
for entry in ".codegraph/" ".review/" ".workflow/backups/" ".ai-memory.md"; do
  if ! grep -qxF "$entry" .gitignore; then
    printf '\n%s\n' "$entry" >> .gitignore
    echo "✓ $(msg "Added $entry to .gitignore" ".gitignore 追加 $entry")"
  fi
done

# 3. Bootstrap thin per-repo config (preserve if already present)
if [ ! -f .workflow/risk-paths.txt ]; then
  cat > .workflow/risk-paths.txt <<'EOF'
# High-risk path patterns (ERE, one per line, # for comments). Matching any line sets risk=high (external review + PR required).
^\.github/
^\.githooks/
^\.husky/
^scripts/workflow/
^\.workflow/
^Makefile$
^AGENTS\.md$
^\.gitignore$
^deploy/
(^|/)Dockerfile$
EOF
  echo "✓ $(msg "Created .workflow/risk-paths.txt (append your high-risk domain paths)" "生成 .workflow/risk-paths.txt（请按本仓高危业务模块追加）")"
fi

if [ ! -f .workflow/review-rules.txt ]; then
  echo "Enforce project AGENTS.md invariants on security, auth, concurrency, and data integrity; never leak secrets or bypass access controls." > .workflow/review-rules.txt
  echo "✓ $(msg "Created .workflow/review-rules.txt" "生成 .workflow/review-rules.txt")"
fi

if [ ! -f .workflow/pr-checks.conf ]; then
  cat > .workflow/pr-checks.conf <<'EOF'
# Path-triggered PR body checks (4 TAB-separated columns):
# path_regex	checkbox_label	skip_tag_prefix	hint
EOF
  echo "✓ $(msg "Created .workflow/pr-checks.conf" "生成 .workflow/pr-checks.conf")"
fi

if [ ! -f .github/pull_request_template.md ]; then
  cp "$tpl/.github/pull_request_template.md" .github/pull_request_template.md
  echo "✓ $(msg "Created .github/pull_request_template.md" "生成 .github/pull_request_template.md")"
fi

if [ ! -f .github/dependabot.yml ]; then
  bash scripts/workflow/gen-dependabot.sh "$PWD"
fi

# 4. Wire pre-push & pre-commit hooks (respect .husky, chain-forward any legacy .git/hooks/*, backup before overwriting)
if [ -d .husky ]; then
  if [ ! -f .husky/pre-push ]; then
    cat > .husky/pre-push <<'EOF'
#!/usr/bin/env sh
. "$(dirname -- "$0")/_/husky.sh"
exec bash scripts/workflow/pre-push.sh "$@"
EOF
    chmod +x .husky/pre-push
    echo "✓ $(msg "Added .husky/pre-push" "新增 .husky/pre-push")"
  elif ! grep -qF "scripts/workflow/pre-push.sh" .husky/pre-push; then
    mkdir -p "$backup_dir/.husky"
    cp -p .husky/pre-push "$backup_dir/.husky/pre-push"
    mv .husky/pre-push .husky/pre-push.local
    chmod +x .husky/pre-push.local
    cat > .husky/pre-push <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
stdin_tmp="$(mktemp)"
trap 'rm -f "$stdin_tmp"' EXIT
cat > "$stdin_tmp"
if [ -x "$(dirname -- "$0")/pre-push.local" ]; then
  "$(dirname -- "$0")/pre-push.local" "$@" < "$stdin_tmp"
fi
bash scripts/workflow/pre-push.sh "$@" < "$stdin_tmp"
EOF
    chmod +x .husky/pre-push
    echo "✓ $(msg "Wrapped existing .husky/pre-push -> .husky/pre-push.local with stdin forwarding (backup in $backup_dir/.husky/pre-push)" "已将现有 .husky/pre-push 迁为 pre-push.local 子进程双路透传（备份于 $backup_dir/.husky/pre-push）")"
  fi
else
  mkdir -p .githooks
  if [ ! -f .githooks/pre-commit ]; then
    cat > .githooks/pre-commit <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
common_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
local_hook="${common_dir:+$common_dir/hooks/pre-commit}"
if [ -n "$local_hook" ] && [ -x "$local_hook" ] && [ ! "$local_hook" -ef "$0" ]; then
  "$local_hook" "$@"
fi
cd "$(git rev-parse --show-toplevel)"
staged="$(git -c core.quotepath=false diff --cached --name-only --diff-filter=ACMR -z | tr '\0' '\n')"
[ -z "$staged" ] && exit 0
fail=0
err() { echo "❌ pre-commit: $*" >&2; fail=1; }

forbidden="$(printf '%s\n' "$staged" | grep -E '(^|/)\.env($|\.)|(^|/)(dist|node_modules|uploads|tmp|logs|\.history|\.codegraph|\.review)/|\.(pem|key|p12)$' | grep -vE '(^|/)\.env\.example$' || true)"
[ -n "$forbidden" ] && err "Forbidden files staged:
$forbidden"

if command -v gitleaks >/dev/null 2>&1; then
  gitleaks git --staged --no-banner --redact >/dev/null 2>&1 || gitleaks protect --staged --no-banner --redact || err "gitleaks detected suspected secret"
else
  diff_tmp="$(mktemp)"
  trap 'rm -f "$diff_tmp"' EXIT
  git diff --cached -U0 > "$diff_tmp"
  if grep -E '^\+' "$diff_tmp" | grep -E -- '-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[0-9A-Za-z]{36}|sk-[0-9A-Za-z]{32,}' >/dev/null; then
    err "Staged diff contains suspected private key or token"
  fi
fi

conflicts="$(git diff --cached -U0 | grep -nE '^\+(<{7} |={7}$|>{7} )' || true)"
[ -n "$conflicts" ] && err "Staged diff contains unresolved merge conflict markers"

for doc_limit in "AGENTS.md:150" "CLAUDE.md:150"; do
  doc="${doc_limit%%:*}"; limit="${doc_limit##*:}"
  if grep -qx "$doc" <<< "$staged"; then
    lines="$(git show ":$doc" | wc -l | tr -d ' ')"
    [ "$lines" -gt "$limit" ] && err "$doc has $lines lines (budget: <= $limit)"
  fi
done

[ "$fail" = 0 ] || exit 1
EOF
    chmod +x .githooks/pre-commit
    echo "✓ $(msg "Added .githooks/pre-commit (chains .git/hooks/pre-commit if present)" "新增 .githooks/pre-commit（自动透传原有 .git/hooks/pre-commit）")"
  fi

  new_pre_push="$(mktemp)"
  cat > "$new_pre_push" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
stdin_tmp="$(mktemp)"
trap 'rm -f "$stdin_tmp"' EXIT
cat > "$stdin_tmp"
common_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
local_hook="${common_dir:+$common_dir/hooks/pre-push}"
if [ -n "$local_hook" ] && [ -x "$local_hook" ] && [ ! "$local_hook" -ef "$0" ]; then
  "$local_hook" "$@" < "$stdin_tmp"
fi
bash scripts/workflow/pre-push.sh "$@" < "$stdin_tmp"
EOF
  backup_if_diff "$new_pre_push" ".githooks/pre-push"
  mv "$new_pre_push" .githooks/pre-push
  chmod +x .githooks/pre-push
  git config core.hooksPath .githooks
  echo "✓ $(msg "Configured .githooks/pre-push (chains .git/hooks/pre-push) & enabled core.hooksPath=.githooks" "接入 .githooks/pre-push（自动透传原有 .git/hooks/pre-push）并启用 core.hooksPath=.githooks")"
fi
link_post_commit_hook

# 5. Fail-closed Makefile skeleton (never overwrites existing Makefile)
if [ ! -f Makefile ]; then
  cat > Makefile <<'EOF'
.PHONY: hooks verify verify-full risk review

hooks:
	git config core.hooksPath .githooks

verify:
	@echo "❌ Configure 'make verify' in Makefile (lint + typecheck + unit tests) before pushing." >&2
	@exit 1

verify-full: verify

risk:
	@scripts/workflow/risk.sh

review:
	@scripts/workflow/review.sh
EOF
  echo "✓ $(msg "Created fail-closed Makefile skeleton (replace 'verify' with your lint/test commands)" "生成 fail-closed Makefile 骨架（请将 verify 替换为本仓真实校验命令）")"
fi

echo "✅ $(msg "Initialization complete: customize .workflow/risk-paths.txt, Makefile 'verify', and protect /.github/workflows/ via CODEOWNERS." "初始化完成：请补充 .workflow/risk-paths.txt 与 Makefile verify 目标，并建议通过 CODEOWNERS 保护 /.github/workflows/。")"
