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

is_git_clean_tracked() {
  local f="$1"
  git rev-parse --verify HEAD >/dev/null 2>&1 \
    && git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 \
    && git diff --quiet -- "$f" 2>/dev/null \
    && git diff --cached --quiet -- "$f" 2>/dev/null
}

backup_if_diff() {
  local src="$1" dest="$2"
  [ -e "$dest" ] && ! cmp -s "$src" "$dest" || return 0
  if [ "$mode" = "--sync" ] && is_git_clean_tracked "$dest"; then
    return 0
  fi
  mkdir -p "$backup_dir/$(dirname "$dest")"
  cp -p "$dest" "$backup_dir/$dest"
  echo "📦 $(msg "Backed up existing $dest -> $backup_dir/$dest" "已备份原有 $dest -> $backup_dir/$dest")"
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
# Example (uncomment and tailor to your repo paths; matches the default PR template):
# ^(server|web)/src/	Core business-flow/UI smoke passed	Smoke test skipped	Core API or UI flow changed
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

# 4. Wire pre-push & pre-commit hooks (respect .husky & custom core.hooksPath, chain existing hooks, backup before overwriting)
existing_hp="$(git config --local --get core.hooksPath || true)"
use_husky=0
hooks_dir=".githooks"
keep_custom_hp=0
ext_hooks_dir=""

if { [ -z "$existing_hp" ] && [ -d .husky ]; } \
  || [[ "$existing_hp" == .husky || "$existing_hp" == .husky/* || "$existing_hp" == ./.husky || "$existing_hp" == ./.husky/* || "$existing_hp" == */.husky || "$existing_hp" == */.husky/_ ]]; then
  use_husky=1
elif [ -n "$existing_hp" ]; then
  expanded_hp="${existing_hp/#\~/$HOME}"
  expanded_hp="${expanded_hp%/}"
  pwd_phys="$(pwd -P)"
  hp_phys=""
  [ -d "$expanded_hp" ] && hp_phys="$(cd "$expanded_hp" 2>/dev/null && pwd -P || true)"
  if [ -n "$hp_phys" ] && [[ "$hp_phys" == "$pwd_phys/"* ]]; then
    hooks_dir="${hp_phys#"$pwd_phys"/}"
    [ "$hooks_dir" != ".githooks" ] && keep_custom_hp=1
  else
    case "$expanded_hp" in
      "$PWD"/*)
        hooks_dir="${expanded_hp#"$PWD"/}"
        [ "$hooks_dir" != ".githooks" ] && keep_custom_hp=1
        ;;
      /*|*..*)
        ext_hooks_dir="$expanded_hp"
        hooks_dir=".githooks"
        ;;
      *)
        hooks_dir="${expanded_hp#./}"
        [ "$hooks_dir" != ".githooks" ] && keep_custom_hp=1
        ;;
    esac
  fi
fi

pick_local_dest() {
  local base="$1.local" candidate="$1.local" n=1
  if [ ! -e "$candidate" ] && [ ! -L "$candidate" ]; then
    printf '%s' "$candidate"
    return 0
  fi
  candidate="${base}.${stamp}"
  while [ -e "$candidate" ] || [ -L "$candidate" ]; do
    candidate="${base}.${stamp}.${n}"
    n=$((n + 1))
  done
  printf '%s' "$candidate"
}

make_legacy_tpl() {
  awk '
    /^# workflow-pre-(commit|push)-gate$/ { next }
    /^for local_h in / { skip=1; next }
    skip && /^done$/ { skip=0; next }
    !skip { print }
  ' "$1" > "$2"
}

if [ "$use_husky" = 1 ]; then
  if [ ! -f .husky/pre-push ]; then
    cat > .husky/pre-push <<'EOF'
#!/usr/bin/env sh
# workflow-pre-push-gate
. "$(dirname -- "$0")/_/husky.sh"
exec bash scripts/workflow/pre-push.sh "$@"
EOF
    chmod +x .husky/pre-push
    echo "✓ $(msg "Added .husky/pre-push" "新增 .husky/pre-push")"
  elif ! grep -qF "scripts/workflow/pre-push.sh" .husky/pre-push; then
    mkdir -p "$backup_dir/.husky"
    cp -p .husky/pre-push "$backup_dir/.husky/pre-push"
    husky_local="$(pick_local_dest ".husky/pre-push")"
    mv .husky/pre-push "$husky_local"
    chmod +x "$husky_local"
    cat > .husky/pre-push <<'EOF'
#!/usr/bin/env bash
# workflow-pre-push-gate
set -euo pipefail
stdin_tmp="$(mktemp)"
trap 'rm -f "$stdin_tmp"' EXIT
cat > "$stdin_tmp"
for local_h in "$(dirname -- "$0")"/pre-push.local "$(dirname -- "$0")"/pre-push.local.*; do
  [ -x "$local_h" ] && "$local_h" "$@" < "$stdin_tmp"
done
bash scripts/workflow/pre-push.sh "$@" < "$stdin_tmp"
EOF
    chmod +x .husky/pre-push
    echo "✓ $(msg "Wrapped existing .husky/pre-push -> ${husky_local} with stdin forwarding (backup in $backup_dir/.husky/pre-push)" "已将现有 .husky/pre-push 迁为 ${husky_local} 子进程双路透传（备份于 $backup_dir/.husky/pre-push）")"
  fi
else
  mkdir -p "$hooks_dir"
  new_pre_commit="$(mktemp)"
  legacy_pre_commit="$(mktemp)"
  cat > "$new_pre_commit" <<'EOF'
#!/usr/bin/env bash
# workflow-pre-commit-gate
set -euo pipefail
for local_h in "$(dirname -- "$0")"/pre-commit.local "$(dirname -- "$0")"/pre-commit.local.*; do
  [ -x "$local_h" ] && "$local_h" "$@"
done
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
  make_legacy_tpl "$new_pre_commit" "$legacy_pre_commit"

  keep_user_pc=0
  if [ -f "$hooks_dir/pre-commit" ] \
    && ! cmp -s "$hooks_dir/pre-commit" "$new_pre_commit" \
    && ! cmp -s "$hooks_dir/pre-commit" "$legacy_pre_commit"; then
    if grep -qxF "# workflow-pre-commit-gate" "$hooks_dir/pre-commit" \
      || { grep -qF 'AGENTS.md:150' "$hooks_dir/pre-commit" && grep -qF '.codegraph|\.review' "$hooks_dir/pre-commit"; }; then
      keep_user_pc=1
      echo "ℹ️ $(msg "Preserved customized $hooks_dir/pre-commit" "保留用户已定制的 $hooks_dir/pre-commit")"
    else
      mkdir -p "$backup_dir/$hooks_dir"
      cp -p "$hooks_dir/pre-commit" "$backup_dir/$hooks_dir/pre-commit"
      pc_local="$(pick_local_dest "$hooks_dir/pre-commit")"
      mv "$hooks_dir/pre-commit" "$pc_local"
      chmod +x "$pc_local"
      echo "📦 $(msg "Backed up & chained existing $hooks_dir/pre-commit -> ${pc_local}" "已备份并串接原有 $hooks_dir/pre-commit -> ${pc_local}")"
    fi
  elif [ ! -f "$hooks_dir/pre-commit" ] && [ -n "$ext_hooks_dir" ] && [ -x "$ext_hooks_dir/pre-commit" ] && [ ! -e "$hooks_dir/pre-commit.local" ]; then
    printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$ext_hooks_dir/pre-commit" > "$hooks_dir/pre-commit.local"
    chmod +x "$hooks_dir/pre-commit.local"
  fi

  if [ "$keep_user_pc" = 0 ] && { [ ! -f "$hooks_dir/pre-commit" ] || ! cmp -s "$new_pre_commit" "$hooks_dir/pre-commit"; }; then
    backup_if_diff "$new_pre_commit" "$hooks_dir/pre-commit"
    mv "$new_pre_commit" "$hooks_dir/pre-commit"
    chmod +x "$hooks_dir/pre-commit"
    echo "✓ $(msg "Configured $hooks_dir/pre-commit (chains pre-commit.local* & .git/hooks/pre-commit)" "写入 $hooks_dir/pre-commit（自动透传 pre-commit.local* 与 .git/hooks/pre-commit）")"
  else
    rm -f "$new_pre_commit"
  fi
  rm -f "$legacy_pre_commit"

  new_pre_push="$(mktemp)"
  legacy_pre_push="$(mktemp)"
  cat > "$new_pre_push" <<'EOF'
#!/usr/bin/env bash
# workflow-pre-push-gate
set -euo pipefail
stdin_tmp="$(mktemp)"
trap 'rm -f "$stdin_tmp"' EXIT
cat > "$stdin_tmp"
for local_h in "$(dirname -- "$0")"/pre-push.local "$(dirname -- "$0")"/pre-push.local.*; do
  [ -x "$local_h" ] && "$local_h" "$@" < "$stdin_tmp"
done
common_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
local_hook="${common_dir:+$common_dir/hooks/pre-push}"
if [ -n "$local_hook" ] && [ -x "$local_hook" ] && [ ! "$local_hook" -ef "$0" ]; then
  "$local_hook" "$@" < "$stdin_tmp"
fi
bash scripts/workflow/pre-push.sh "$@" < "$stdin_tmp"
EOF
  make_legacy_tpl "$new_pre_push" "$legacy_pre_push"

  keep_user_wrapped_pp=0
  if [ -f "$hooks_dir/pre-push" ] \
    && ! cmp -s "$hooks_dir/pre-push" "$new_pre_push" \
    && ! cmp -s "$hooks_dir/pre-push" "$legacy_pre_push"; then
    if grep -qF "scripts/workflow/pre-push.sh" "$hooks_dir/pre-push"; then
      keep_user_wrapped_pp=1
      echo "ℹ️ $(msg "Preserved customized $hooks_dir/pre-push (already invokes scripts/workflow/pre-push.sh)" "保留用户自定义的 $hooks_dir/pre-push（已包含 scripts/workflow/pre-push.sh 调用）")"
    else
      mkdir -p "$backup_dir/$hooks_dir"
      cp -p "$hooks_dir/pre-push" "$backup_dir/$hooks_dir/pre-push"
      pp_local="$(pick_local_dest "$hooks_dir/pre-push")"
      mv "$hooks_dir/pre-push" "$pp_local"
      chmod +x "$pp_local"
      echo "📦 $(msg "Backed up & chained existing $hooks_dir/pre-push -> ${pp_local}" "已备份并串接原有 $hooks_dir/pre-push -> ${pp_local}")"
    fi
  elif [ ! -f "$hooks_dir/pre-push" ] && [ -n "$ext_hooks_dir" ] && [ -x "$ext_hooks_dir/pre-push" ] && [ ! -e "$hooks_dir/pre-push.local" ]; then
    printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$ext_hooks_dir/pre-push" > "$hooks_dir/pre-push.local"
    chmod +x "$hooks_dir/pre-push.local"
  fi

  if [ "$keep_user_wrapped_pp" = 0 ] && { [ ! -f "$hooks_dir/pre-push" ] || ! cmp -s "$new_pre_push" "$hooks_dir/pre-push"; }; then
    backup_if_diff "$new_pre_push" "$hooks_dir/pre-push"
    mv "$new_pre_push" "$hooks_dir/pre-push"
    chmod +x "$hooks_dir/pre-push"
  else
    rm -f "$new_pre_push"
  fi
  rm -f "$legacy_pre_push"

  if [ "$keep_custom_hp" = 1 ]; then
    echo "✓ $(msg "Preserved custom core.hooksPath=$existing_hp & wired $hooks_dir/pre-push chaining" "保留原有自定义 core.hooksPath=$existing_hp 并接入 $hooks_dir/pre-push 串接门禁")"
  else
    if [ -n "$ext_hooks_dir" ]; then
      echo "⚠️ $(msg "Previous external core.hooksPath ($existing_hp) lies outside repo; switched local core.hooksPath=.githooks and chained existing hooks" "原有外部 core.hooksPath ($existing_hp) 位于仓库外，已切换本仓 core.hooksPath=.githooks 并串接原钩子")"
    fi
    git config core.hooksPath .githooks
    echo "✓ $(msg "Configured .githooks/pre-push (chains pre-push.local & .git/hooks/pre-push) & enabled core.hooksPath=.githooks" "接入 .githooks/pre-push（自动透传 pre-push.local 与 .git/hooks/pre-push）并启用 core.hooksPath=.githooks")"
  fi
fi
link_post_commit_hook

# 5. Fail-closed Makefile skeleton (never overwrites existing Makefile)
if [ ! -f Makefile ]; then
  cat > Makefile <<'EOF'
.PHONY: hooks verify verify-full smoke risk review

hooks:
	git config core.hooksPath .githooks

verify:
	@echo "❌ Configure 'make verify' in Makefile (lint + typecheck + unit tests) before pushing." >&2
	@exit 1

verify-full: verify

smoke:
	@echo "ℹ️ Configure 'make smoke' in Makefile (API business-flow + DB invariant assertions / lightweight Playwright smoke)." >&2
	@exit 1

risk:
	@scripts/workflow/risk.sh

review:
	@scripts/workflow/review.sh
EOF
  echo "✓ $(msg "Created fail-closed Makefile skeleton (replace 'verify' / 'smoke' with your real commands)" "生成 fail-closed Makefile 骨架（请将 verify / smoke 替换为本仓真实校验命令）")"
fi

echo "✅ $(msg "Initialization complete: customize .workflow/risk-paths.txt, .workflow/pr-checks.conf, Makefile 'verify' / 'smoke', and protect /.github/workflows/ via CODEOWNERS." "初始化完成：请补充 .workflow/risk-paths.txt、.workflow/pr-checks.conf 与 Makefile verify / smoke 目标，并建议通过 CODEOWNERS 保护 /.github/workflows/。")"
