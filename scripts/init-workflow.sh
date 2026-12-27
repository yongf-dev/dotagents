#!/usr/bin/env bash
# 为现有仓或新建仓一键接入/升级标准开发流程门禁（make verify/risk/review + hooks + PR Checklist）。
# 用法：
#   /path/to/dotagents/scripts/init-workflow.sh <repo-dir>          首次接入（生成薄配置 + 通用脚本）
#   /path/to/dotagents/scripts/init-workflow.sh <repo-dir> --sync   仅同步升级通用脚本，不动仓级配置
set -euo pipefail
repo="${1:?用法：init-workflow.sh <repo-dir> [--sync]}"
mode="${2:-init}"
here="$(cd "$(dirname "$0")/.." && pwd)"
tpl="$here/templates/workflow"

[ -e "$repo/.git" ] || { echo "❌ $repo 不是 Git 仓库" >&2; exit 1; }
cd "$repo"

# 1. 始终同步通用脚本与通用工作流（唯一真源：dotagents/templates/workflow/）
mkdir -p scripts/workflow .github/workflows .workflow
cp "$tpl/scripts/workflow/"*.sh scripts/workflow/
chmod +x scripts/workflow/*.sh
cp "$tpl/.github/workflows/pr-checklist.yml" .github/workflows/pr-checklist.yml
echo "✓ 已同步 scripts/workflow/*.sh 与 .github/workflows/pr-checklist.yml"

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
    echo "✓ 已链接 $dest -> $hook_src"
  elif [ -L "$dest" ] && [ ! -e "$dest" ]; then
    ln -sfn "$hook_src" "$dest"
    echo "✓ 已修复失效软链 $dest -> $hook_src"
  fi
}

if [ "$mode" = --sync ]; then
  link_post_commit_hook
  echo "✅ 同步完成（未改动 .workflow/、Makefile、原有 hooks）"
  exit 0
fi

# 2. 补齐 .gitignore
touch .gitignore
for entry in ".codegraph/" ".review/"; do
  if ! grep -qxF "$entry" .gitignore; then
    printf '\n%s\n' "$entry" >> .gitignore
    echo "✓ .gitignore 追加 $entry"
  fi
done

# 3. 首次生成仓级薄配置（已存在则保留）
if [ ! -f .workflow/risk-paths.txt ]; then
  cat > .workflow/risk-paths.txt <<'EOF'
# 高危路径表（ERE，每行一条，# 为注释）。命中任一条即 risk=high（必须外审 + PR）。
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
  echo "✓ 生成 .workflow/risk-paths.txt（请按本仓高危业务模块追加）"
fi

if [ ! -f .workflow/review-rules.txt ]; then
  echo "遵循本仓 AGENTS.md 安全、权限、事务与数据完整性护栏；禁止泄露凭据或绕过鉴权。" > .workflow/review-rules.txt
  echo "✓ 生成 .workflow/review-rules.txt"
fi

if [ ! -f .workflow/pr-checks.conf ]; then
  cat > .workflow/pr-checks.conf <<'EOF'
# 路径触发的额外 PR 描述校验（每行 4 列，TAB 分隔）：
# 路径正则	勾选前缀	跳过标记前缀	提示说明
EOF
  echo "✓ 生成 .workflow/pr-checks.conf"
fi

if [ ! -f .github/pull_request_template.md ]; then
  cp "$tpl/.github/pull_request_template.md" .github/pull_request_template.md
  echo "✓ 生成 .github/pull_request_template.md"
fi

if [ ! -f .github/dependabot.yml ]; then
  bash scripts/workflow/gen-dependabot.sh "$PWD"
fi

# 4. 接入 pre-push（尊重已有 .husky，否则用 .githooks）
if [ -d .husky ]; then
  if [ ! -f .husky/pre-push ]; then
    cat > .husky/pre-push <<'EOF'
#!/usr/bin/env sh
. "$(dirname -- "$0")/_/husky.sh"
exec bash scripts/workflow/pre-push.sh "$@"
EOF
    chmod +x .husky/pre-push
    echo "✓ 新增 .husky/pre-push"
  fi
else
  mkdir -p .githooks
  if [ ! -f .githooks/pre-commit ]; then
    cat > .githooks/pre-commit <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
staged="$(git -c core.quotepath=false diff --cached --name-only --diff-filter=ACMR -z | tr '\0' '\n')"
[ -z "$staged" ] && exit 0
fail=0
err() { echo "❌ pre-commit：$*" >&2; fail=1; }

forbidden="$(printf '%s\n' "$staged" | grep -E '(^|/)\.env($|\.)|(^|/)(dist|node_modules|uploads|tmp|logs|\.history|\.codegraph|\.review)/|\.(pem|key|p12)$' | grep -vE '(^|/)\.env\.example$' || true)"
[ -n "$forbidden" ] && err "以下文件禁止入库：
$forbidden"

if command -v gitleaks >/dev/null 2>&1; then
  gitleaks git --staged --no-banner --redact >/dev/null 2>&1 || gitleaks protect --staged --no-banner --redact || err "gitleaks 检出疑似密钥"
else
  diff_tmp="$(mktemp)"
  trap 'rm -f "$diff_tmp"' EXIT
  git diff --cached -U0 > "$diff_tmp"
  if grep -E '^\+' "$diff_tmp" | grep -E -- '-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[0-9A-Za-z]{36}|sk-[0-9A-Za-z]{32,}' >/dev/null; then
    err "暂存内容含疑似私钥或访问令牌"
  fi
fi

conflicts="$(git diff --cached -U0 | grep -nE '^\+(<{7} |={7}$|>{7} )' || true)"
[ -n "$conflicts" ] && err "暂存内容含未解决的冲突标记"

for doc_limit in "AGENTS.md:150" "CLAUDE.md:150"; do
  doc="${doc_limit%%:*}"; limit="${doc_limit##*:}"
  if grep -qx "$doc" <<< "$staged"; then
    lines="$(git show ":$doc" | wc -l | tr -d ' ')"
    [ "$lines" -gt "$limit" ] && err "$doc 共 $lines 行，超出预算 $limit 行"
  fi
done

[ "$fail" = 0 ] || exit 1
EOF
    chmod +x .githooks/pre-commit
    echo "✓ 新增 .githooks/pre-commit"
  fi
  cat > .githooks/pre-push <<'EOF'
#!/usr/bin/env bash
exec bash scripts/workflow/pre-push.sh "$@"
EOF
  chmod +x .githooks/pre-push
  git config core.hooksPath .githooks
  echo "✓ 接入 .githooks/pre-push 并启用 core.hooksPath=.githooks"
fi
link_post_commit_hook

# 5. Makefile 统一入口（不覆盖已有，只提示或生成骨架）
if [ ! -f Makefile ]; then
  cat > Makefile <<'EOF'
.PHONY: hooks verify verify-full risk review

hooks:
	git config core.hooksPath .githooks

verify:
	@echo "请按本仓技术栈实现 make verify（lint + 类型检查 + 定向测试）"

verify-full: verify

risk:
	@scripts/workflow/risk.sh

review:
	@scripts/workflow/review.sh
EOF
  echo "✓ 生成 Makefile 骨架（请按本仓技术栈补全 verify 目标）"
fi

echo "✅ 初始化完成：请按需补充 .workflow/risk-paths.txt 与 Makefile verify 目标"
