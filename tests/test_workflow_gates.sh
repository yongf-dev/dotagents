#!/usr/bin/env bash
# tests/test_workflow_gates.sh — 覆盖 design-review.sh、review.sh、risk.sh 与 pre-push.sh 全路径单测（含失败与边界分支）
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d /tmp/test-workflow-gates.XXXXXX)"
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

assert_contains() {
  local name="$1" needle="$2" haystack="$3"
  if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
    echo "  PASS: $name"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $name (missing [$needle] in [$haystack])" >&2
    FAIL=$((FAIL + 1))
  fi
}

# ============================================================================
# 准备 mock codex 与 mock claude
FAKE_BIN="$TMP_DIR/fake_bin"
STATE_DIR="$TMP_DIR/mock_state"
mkdir -p "$FAKE_BIN" "$STATE_DIR"

cat > "$FAKE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
stdin_body="$(cat || true)"
printf '%s\n' "$(printf '%s' "$*" | tr '\n' ' ')" >> "${MOCK_STATE_DIR}/codex_calls.log"
printf '%s' "$stdin_body" > "${MOCK_STATE_DIR}/last_codex_stdin.txt"
case "${MOCK_CODEX_MODE:-block}" in
  pass)
    echo "结论：通过"
    echo "- [建议] 命名可微调"
    exit 0
    ;;
  block)
    echo "结论：阻塞"
    echo "- [阻断] 缺少幂等键与平滑迁移回滚"
    exit 0
    ;;
  exit1)
    echo "upstream error" >&2
    exit 1
    ;;
  exit0_ratelimit)
    echo "Rate limit exceeded, retry in 10m."
    exit 0
    ;;
  exit0_malformed)
    echo "Looks mostly fine except lock ordering."
    exit 0
    ;;
esac
EOF

cat > "$FAKE_BIN/claude" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null || true
printf '%s\n' "$*" >> "${MOCK_STATE_DIR}/claude_calls.log"
case "${MOCK_CLAUDE_MODE:-block}" in
  pass)
    echo "结论：通过"
    echo "- Claude 回退核验通过"
    exit 0
    ;;
  block)
    echo "结论：阻塞"
    echo "- [阻断] Claude 回退检出风险"
    exit 0
    ;;
  fail)
    echo "claude error" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$FAKE_BIN/codex" "$FAKE_BIN/claude"
export MOCK_STATE_DIR="$STATE_DIR"

export GATES_LANG=zh
# ============================================================================
echo "=== Suite 1: pre-push.sh 空远端首次初始化与异常远端拦截 ==="
git init --bare -b master "$TMP_DIR/origin.git" >/dev/null 2>&1
git clone "$TMP_DIR/origin.git" "$TMP_DIR/repo" >/dev/null 2>&1
cd "$TMP_DIR/repo"
git config user.name "Gate Tester"
git config user.email "gate@example.com"

bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/repo" >/dev/null
cat > Makefile <<'EOF'
.PHONY: hooks verify verify-full risk review
hooks:
	git config core.hooksPath .githooks
verify:
	@echo "VERIFY_RAN_MARKER"
verify-full: verify
risk:
	@scripts/workflow/risk.sh
review:
	@scripts/workflow/review.sh
EOF
printf '^src/wallet\\.py$\n' >> .workflow/risk-paths.txt
mkdir -p src tests
echo "x = 1" > src/app.py
git add -A
git commit -m "chore: initial commit" >/dev/null

# 1.1 空远端先推非默认分支 -> 必须拦截
git checkout -qb feat/before-master
echo "y = 2" > src/other.py
git add src/other.py && git commit -m "feat: before master" >/dev/null
set +e
pre_feat_out="$(git push -u origin feat/before-master 2>&1)"
pre_feat_rc=$?
set -e
assert_eq "空远端禁止先推特性分支" "1" "$((pre_feat_rc != 0 ? 1 : 0))"
assert_contains "空远端先推特性分支报错提示" "尚无默认分支 master" "$pre_feat_out"

# 1.2 不可达远端 -> git push 与 pre-push.sh 直接调用均必须拦截
git checkout -q master
git remote add broken "$TMP_DIR/nonexistent.git"
set +e
git push broken master >/dev/null 2>&1
broken_git_rc=$?
broken_out="$(printf 'refs/heads/master %s refs/heads/master 0000000000000000000000000000000000000000\n' "$(git rev-parse HEAD)" | scripts/workflow/pre-push.sh broken 2>&1)"
broken_rc=$?
set -e
assert_eq "git push 不可达远端拦截" "1" "$((broken_git_rc != 0 ? 1 : 0))"
assert_eq "pre-push.sh 不可达远端直接拦截" "1" "$((broken_rc != 0 ? 1 : 0))"
assert_contains "不可达远端报错提示" "无法连接远端 broken" "$broken_out"

# 1.2b 远端已有其他分支（如 main）但缺少配置的默认分支 master -> 禁止误走首次空仓初始化
git init --bare -b main "$TMP_DIR/nonempty_no_master.git" >/dev/null 2>&1
git init -b main "$TMP_DIR/seed_main" >/dev/null 2>&1
git -C "$TMP_DIR/seed_main" config user.name "Gate Tester"
git -C "$TMP_DIR/seed_main" config user.email "gate@example.com"
echo "seed" > "$TMP_DIR/seed_main/README.md"
git -C "$TMP_DIR/seed_main" add README.md
git -C "$TMP_DIR/seed_main" commit -m "chore: seed main" >/dev/null
git -C "$TMP_DIR/seed_main" push --quiet "$TMP_DIR/nonempty_no_master.git" HEAD:refs/heads/main
git remote add mainonly "$TMP_DIR/nonempty_no_master.git"
git config --local workflow.defaultBranch master
set +e
mainonly_out="$(git push mainonly master 2>&1)"
mainonly_rc=$?
set -e
git config --local --unset workflow.defaultBranch
assert_eq "远端已有其他分支但无 master 时拦截" "1" "$((mainonly_rc != 0 ? 1 : 0))"
assert_contains "提示核对 DEFAULT_BRANCH" "已有其他分支但缺少默认分支 master" "$mainonly_out"

# 1.2c 非空远端未配置 workflow.defaultBranch 且 HEAD 无法解析为分支时 -> fail-closed 拒绝推送
git init --bare -b main "$TMP_DIR/detached_head_remote.git" >/dev/null 2>&1
git -C "$TMP_DIR/seed_main" push --quiet "$TMP_DIR/detached_head_remote.git" HEAD:refs/heads/main
git -C "$TMP_DIR/detached_head_remote.git" update-ref --no-deref HEAD "$(git -C "$TMP_DIR/seed_main" rev-parse HEAD)"
git remote add detachedhead "$TMP_DIR/detached_head_remote.git"
set +e
detached_out="$(git push detachedhead master 2>&1)"
detached_rc=$?
set -e
assert_eq "非空远端 HEAD 无法解析时 fail-closed 拦截" "1" "$((detached_rc != 0 ? 1 : 0))"
assert_contains "提示配置 workflow.defaultBranch" "无法确定非空远端 detachedhead 的默认分支" "$detached_out"

# 1.3 空远端首次正常 git push -u origin master -> 必须成功且执行 make verify
set +e
boot_out="$(git push -u origin master 2>&1)"
boot_rc=$?
set -e
assert_eq "空远端首次推送 master 成功" "0" "$boot_rc"
assert_contains "首次推送 master 触发 make verify" "VERIFY_RAN_MARKER" "$boot_out"

# 1.4 已有远端 master 后，高危改动直推 master -> 必须拦截（即使伪造 DEFAULT_BRANCH 环境变量）
mkdir -p src
echo "balance = 0" > src/wallet.py
git add src/wallet.py && git commit -m "feat: high risk direct on master" >/dev/null
set +e
direct_out="$(git push origin master 2>&1)"
direct_rc=$?
env_bypass_out="$(DEFAULT_BRANCH=feat/before-master git push origin master 2>&1)"
env_bypass_rc=$?
set -e
assert_eq "高危改动直推 master 被拦截" "1" "$((direct_rc != 0 ? 1 : 0))"
assert_contains "高危直推 master 报错提示" "高风险改动禁止直推 master" "$direct_out"
assert_eq "伪造 DEFAULT_BRANCH 环境变量无法绕过主干拦截" "1" "$((env_bypass_rc != 0 ? 1 : 0))"
assert_contains "伪造 DEFAULT_BRANCH 仍拦截 master" "高风险改动禁止直推 master" "$env_bypass_out"
git reset --hard origin/master >/dev/null

# ============================================================================
echo "=== Suite 2: risk.sh 文档 / 测试与锁文件 / 业务代码 / 高危路径分级 ==="

# 2.1 纯文档 -> none
git checkout -qb test/docs-only origin/master
mkdir -p docs
echo "# doc" > docs/guide.md
echo "# readme" > README.md
git add docs/guide.md README.md && git commit -m "docs: update" >/dev/null
r_docs="$(scripts/workflow/risk.sh --head HEAD)"
assert_eq "纯文档判 none" "none" "${r_docs%%$'\n'*}"

# 2.2 1 业务代码 + 4 测试文件 + package-lock.json -> low（不再误判 high，也不判 none）
git checkout -qb test/one-prod-many-tests origin/master
echo "x = 2" > src/app.py
echo "{}" > package-lock.json
echo "t1" > tests/test_one.py
echo "t2" > tests/two_test.py
echo "t3" > src/app.test.ts
echo "t4" > src/app.spec.tsx
git add -A && git commit -m "fix: 1 prod + 5 non-prod" >/dev/null
r_mixed="$(scripts/workflow/risk.sh --head HEAD)"
assert_eq "1 业务 + 4 单测 + 1 lock 判 low" "low" "${r_mixed%%$'\n'*}"
assert_contains "输出业务代码与测试文件说明" "业务代码文件数 1 ≤ 3（另含测试/锁文件 5 个）" "$r_mixed"

# 2.3 仅改测试文件 -> low（确保 pre-push 仍跑 make verify，不误判 none）
git checkout -qb test/only-tests origin/master
mkdir -p tests
echo "t1" > tests/test_only.py
git add tests/test_only.py && git commit -m "test: only test" >/dev/null
r_only_test="$(scripts/workflow/risk.sh --head HEAD)"
assert_eq "仅改单测判 low（仍触发 verify）" "low" "${r_only_test%%$'\n'*}"

# 2.4 4 个业务代码文件 -> high
git checkout -qb test/four-prod origin/master
for f in a b c d; do echo "v=1" > "src/${f}.py"; done
git add src/*.py && git commit -m "feat: 4 prod files" >/dev/null
r_four="$(scripts/workflow/risk.sh --head HEAD)"
assert_eq "4 个业务代码文件判 high" "high" "${r_four%%$'\n'*}"
assert_contains "4 业务代码原因" "业务代码文件数 4 > 3" "$r_four"

# 2.5 高危路径优先于一切
git checkout -qb test/high-path origin/master
echo "w=1" > src/wallet.py
git add src/wallet.py && git commit -m "feat: touch wallet" >/dev/null
r_high="$(scripts/workflow/risk.sh --head HEAD)"
assert_eq "命中高危路径判 high" "high" "${r_high%%$'\n'*}"

# ============================================================================
echo "=== Suite 3: design-review.sh 参数校验、体积门禁、回退链、增量复审与 2 轮熔断 ==="
git checkout -qb feat/design-gate origin/master
DIGEST_DIR="$TMP_DIR/digests"
mkdir -p "$DIGEST_DIR"

# 3.1 缺参数 / 文件不存在 / 空文件 -> exit 1
set +e
scripts/workflow/design-review.sh >/dev/null 2>&1; rc_noarg=$?
scripts/workflow/design-review.sh "$DIGEST_DIR/missing.md" >/dev/null 2>&1; rc_missing=$?
: > "$DIGEST_DIR/empty.md"
scripts/workflow/design-review.sh "$DIGEST_DIR/empty.md" >/dev/null 2>&1; rc_empty=$?
set -e
assert_eq "缺参数返回 1" "1" "$rc_noarg"
assert_eq "文件不存在返回 1" "1" "$rc_missing"
assert_eq "空文件返回 1" "1" "$rc_empty"

# 3.2 超过 120 行 -> exit 7；超过 6144 字节（仅 20 行）-> exit 7
python3 -c 'print("\n".join(f"line {i}" for i in range(125)))' > "$DIGEST_DIR/too_many_lines.md"
python3 -c 'print("\n".join("X" * 350 for _ in range(20)))' > "$DIGEST_DIR/too_many_bytes.md"
set +e
PATH="$FAKE_BIN:$PATH" scripts/workflow/design-review.sh "$DIGEST_DIR/too_many_lines.md" >/dev/null 2>&1; rc_lines=$?
PATH="$FAKE_BIN:$PATH" scripts/workflow/design-review.sh "$DIGEST_DIR/too_many_bytes.md" >/dev/null 2>&1; rc_bytes=$?
set -e
assert_eq "超 120 行拦截返回 7" "7" "$rc_lines"
assert_eq "超 6144 字节拦截返回 7" "7" "$rc_bytes"

# 3.3 三种 Codex 异常下的 Claude 回退（默认锁 sonnet + 支持自定义模型）+ 双端异常 exit 3
printf '# 审核单\n- 方案 v1\n' > "$DIGEST_DIR/fb.md"
for mode in exit1 exit0_ratelimit exit0_malformed; do
  rm -rf .review "$STATE_DIR"/*
  set +e
  PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="$mode" MOCK_CLAUDE_MODE="pass" \
    scripts/workflow/design-review.sh "$DIGEST_DIR/fb.md" --slug fb >/dev/null 2>&1
  rc_fb=$?
  set -e
  exec_fb="$(sed -n '1p' .review/design-*.md)"
  assert_eq "故障模式 $mode 回退通过返回 0" "0" "$rc_fb"
  assert_eq "故障模式 $mode 记录 Claude 回退执行方" "审核执行方：Claude Code（Codex 回退）" "$exec_fb"
  assert_contains "故障模式 $mode 回退默认锁定 --model sonnet" "--model sonnet" "$(cat "$STATE_DIR/claude_calls.log")"
done

rm -rf .review "$STATE_DIR"/*
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit1" MOCK_CLAUDE_MODE="pass" CLAUDE_REVIEW_MODEL="haiku" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/fb.md" --slug fbmodel >/dev/null 2>&1
assert_contains "design-review.sh 支持 CLAUDE_REVIEW_MODEL 覆盖" "--model haiku" "$(cat "$STATE_DIR/claude_calls.log")"

rm -rf .review
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit0_ratelimit" MOCK_CLAUDE_MODE="fail" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/fb.md" --slug bothfail >/dev/null 2>&1
rc_both=$?
set -e
assert_eq "Codex 与 Claude 均失败返回 3" "3" "$rc_both"
assert_eq "双端失败仍记录已消耗 1 轮防死循环" "1" "$(sed -n '1p' .review/.design-state-*)"

# 3.4 首轮 full(medium) 阻塞 -> 未改重跑空转拦截(exit 1) -> 修改后二轮 incr(自动降 low) 通过 -> 重复重跑命中缓存(0 调用)
rm -rf .review "$STATE_DIR"/*
printf '# 套餐支付设计审核单\n- 接口无幂等键\n- 同批 DROP COLUMN\n' > "$DIGEST_DIR/combo.md"

set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" DESIGN_EFFORT="medium" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/combo.md" --slug combo >/dev/null 2>&1
rc_r1=$?
set -e
assert_eq "第 1 轮阻塞返回 5" "5" "$rc_r1"
calls_after_r1="$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
assert_eq "第 1 轮调用 Codex 1 次" "1" "$calls_after_r1"
assert_contains "第 1 轮使用 medium 强度" "model_reasoning_effort=medium" "$(cat "$STATE_DIR/codex_calls.log")"

# 未修改文件直接重跑 -> exit 1 且不调模型
set +e
unmod_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/design-review.sh "$DIGEST_DIR/combo.md" --slug combo 2>&1)"
rc_unmod=$?
set -e
assert_eq "未修改重跑拦截返回 1" "1" "$rc_unmod"
assert_eq "未修改重跑 0 次模型调用" "1" "$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"

# 原地修改审核单后跑第 2 轮 -> 自动走 incr + low，喂入 diff
printf '# 套餐支付设计审核单\n- 新增客户端 Idempotency-Key 唯一索引\n- 分两期双写兼容迁移，不删旧列\n' > "$DIGEST_DIR/combo.md"
set +e
r2_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" DESIGN_EFFORT="medium" scripts/workflow/design-review.sh "$DIGEST_DIR/combo.md" --slug combo 2>&1)"
rc_r2=$?
set -e
assert_eq "第 2 轮增量复审通过返回 0" "0" "$rc_r2"
assert_contains "第 2 轮自动进入 incr 模式" "模式：incr" "$r2_out"
assert_contains "第 2 轮自动降为 low 强度" "model_reasoning_effort=low" "$(tail -n 1 "$STATE_DIR/codex_calls.log")"
assert_contains "第 2 轮 stdin 为 diff 补丁" "+- 新增客户端 Idempotency-Key" "$(cat "$STATE_DIR/last_codex_stdin.txt")"

# 已通过版本再次执行 -> 命中缓存 0 调用
calls_before_cache="$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/combo.md" --slug combo >/dev/null
calls_after_cache="$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
assert_eq "已通过版本缓存复用 0 模型调用" "$calls_before_cache" "$calls_after_cache"

# 3.5 连续 2 轮阻塞后，第 3 轮触发硬熔断 exit 6（0 模型调用）
rm -rf .review "$STATE_DIR"/*
printf 'v1\n' > "$DIGEST_DIR/cap.md"
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/cap.md" --slug cap >/dev/null 2>&1
printf 'v2\n' > "$DIGEST_DIR/cap.md"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/cap.md" --slug cap >/dev/null 2>&1
printf 'v3\n' > "$DIGEST_DIR/cap.md"
cap_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/design-review.sh "$DIGEST_DIR/cap.md" --slug cap 2>&1)"
rc_cap=$?
set -e
assert_eq "第 3 轮触发硬熔断返回 6" "6" "$rc_cap"
assert_eq "第 3 轮熔断不消耗模型调用（仍为 2 次）" "2" "$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
assert_contains "记录 usage.log 台账" "type=design" "$(cat .review/usage.log)"

# 3.6 纯中文文件名不撞车（套餐方案.md vs 库存方案.md 独立计数、独立状态）
rm -rf .review "$STATE_DIR"/*
printf '# 套餐方案\n- v1\n' > "$DIGEST_DIR/套餐方案.md"
printf '# 库存方案\n- v1\n' > "$DIGEST_DIR/库存方案.md"
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/套餐方案.md" >/dev/null 2>&1; rc_cn1=$?
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass"  scripts/workflow/design-review.sh "$DIGEST_DIR/库存方案.md" >/dev/null 2>&1; rc_cn2=$?
set -e
assert_eq "中文文件名 1（套餐方案）独立运行返回 5" "5" "$rc_cn1"
assert_eq "中文文件名 2（库存方案）不撞车返回 0" "0" "$rc_cn2"
assert_eq "生成 2 份独立的设计审核记录文件" "2" "$(ls .review/design-*.md | wc -l | tr -d ' ')"

# 3.7 真实双进程并发互斥锁拦截
rm -rf .review "$STATE_DIR"/*
printf '# lock test\n' > "$DIGEST_DIR/locked.md"
cat > "$FAKE_BIN/codex_slow_wrap" <<'EOF'
#!/usr/bin/env bash
sleep 0.5
echo "结论：通过"
EOF
chmod +x "$FAKE_BIN/codex_slow_wrap"
SLOW_BIN="$TMP_DIR/slow_bin"
mkdir -p "$SLOW_BIN"
cp "$FAKE_BIN/codex_slow_wrap" "$SLOW_BIN/codex"
PATH="$SLOW_BIN:$PATH" scripts/workflow/design-review.sh "$DIGEST_DIR/locked.md" --slug locked >/dev/null 2>&1 &
bg_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  ls .review/.design-lock-* >/dev/null 2>&1 && break
  sleep 0.05
done
set +e
lock_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/design-review.sh "$DIGEST_DIR/locked.md" --slug locked 2>&1)"
rc_lock=$?
set -e
wait "$bg_pid" || true
assert_eq "真实双进程并发执行时第 2 进程被锁拦截返回 1" "1" "$rc_lock"
assert_contains "并发锁提示信息" "禁止并发重跑" "$lock_out"

# 3.8 伪造不完整通过文件（摘要指纹不匹配）不可命中缓存绕过（绝不返回 0）
rm -rf .review "$STATE_DIR"/*
printf '# forge test\n' > "$DIGEST_DIR/forge.md"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/design-review.sh "$DIGEST_DIR/forge.md" --slug forge >/dev/null 2>&1
rec_file="$(ls .review/design-*__forge.md)"
rm -f .review/.design-prev-*__forge.md
sed -i.bak 's/^摘要指纹：.*/摘要指纹：wrong_sha/' "$rec_file" && rm -f "${rec_file}.bak"
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/forge.md" --slug forge >/dev/null 2>&1
rc_forge=$?
set -e
assert_eq "指纹不匹配的伪造记录不可绕过审核（真实调用返回 5）" "5" "$rc_forge"

# 3.9 非法执行方（空格或未知名称）不可命中缓存绕过
rm -rf .review "$STATE_DIR"/*
printf '# exec forge\n' > "$DIGEST_DIR/execforge.md"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/design-review.sh "$DIGEST_DIR/execforge.md" --slug execforge >/dev/null 2>&1
rec_file="$(ls .review/design-*__execforge.md)"
rm -f .review/.design-prev-*__execforge.md
sed -i.bak 's/^审核执行方：.*/审核执行方：   /' "$rec_file" && rm -f "${rec_file}.bak"
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/design-review.sh "$DIGEST_DIR/execforge.md" --slug execforge >/dev/null 2>&1
rc_execforge=$?
set -e
assert_eq "空白/非法审核执行方不可绕过缓存（真实调用返回 5）" "5" "$rc_execforge"

# 3.10 --mode 参数校验（缺参/非法值/flag 吞参拦截）与 --mode audit 专项审核模式（双语提示词切换、缓存隔离、二轮增量与台账类型）
rm -rf .review "$STATE_DIR"/*
printf '# Audit Plan\n- Cover happy path checkout and static list page\n' > "$DIGEST_DIR/audit_plan.md"
set +e
scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --mode >/dev/null 2>&1; rc_mode_noarg=$?
scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --mode unknown >/dev/null 2>&1; rc_mode_bad=$?
scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug >/dev/null 2>&1; rc_slug_noarg=$?
scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug --mode audit >/dev/null 2>&1; rc_slug_flag=$?
set -e
assert_eq "--mode 缺参数返回 1" "1" "$rc_mode_noarg"
assert_eq "--mode 非法值返回 1" "1" "$rc_mode_bad"
assert_eq "--slug 缺参数返回 1" "1" "$rc_slug_noarg"
assert_eq "--slug 后跟 flag 不误吞（返回 1）" "1" "$rc_slug_flag"

PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug sameplan >/dev/null 2>&1
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug sameplan --mode audit >/dev/null 2>&1
rc_audit_r1=$?
set -e
assert_eq "同文件切换 --mode audit 独立计费不串用 arch 通过缓存（返回 5）" "5" "$rc_audit_r1"
assert_contains "--mode audit 首轮切换测试与验收方案审核官提示词" "只读测试与验收方案审核官" "$(tail -n 1 "$STATE_DIR/codex_calls.log")"
assert_contains "--mode audit 写入 type=audit-plan 台账" "type=audit-plan" "$(tail -n 1 .review/usage.log)"

printf '# Audit Plan\n- Add reverse transitions, IDOR negative tests, DB ledger invariants, and dynamic modal stress states\n' > "$DIGEST_DIR/audit_plan.md"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug sameplan --mode audit >/dev/null 2>&1
assert_contains "--mode audit 二轮增量复审保留 audit 类型提示词" "只读测试与验收方案复审官" "$(tail -n 1 "$STATE_DIR/codex_calls.log")"

set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" \
  scripts/workflow/design-review.sh "$DIGEST_DIR/audit_plan.md" --slug audit-sameplan --mode arch >/dev/null 2>&1
rc_arch_prefix=$?
set -e
assert_eq "arch 模式 --slug audit-sameplan 不与 audit 模式 sameplan 碰撞（返回 5）" "5" "$rc_arch_prefix"

# ============================================================================
echo "=== Suite 4: review.sh 风险感知强度分级、Claude 模型锁定、增量降档与 3 轮熔断 ==="

# 4.1 低风险分支（≤3 普通文件）默认免审 exit 0 且 0 次模型调用
git checkout -qb feat/review-low origin/master
rm -rf .review "$STATE_DIR"/*
echo "x = 10" > src/app.py
git add src/app.py && git commit -m "feat: low risk change" >/dev/null
low_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/review.sh 2>&1)"
assert_contains "低风险改动免审跳过" "免审" "$low_out"
assert_eq "低风险免审不调 Codex" "0" "$( [ -f "$STATE_DIR/codex_calls.log" ] && wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ' || echo 0 )"

# 4.2 存在未提交改动时拦截 exit 1
git checkout -qb feat/review-four origin/master
rm -rf .review "$STATE_DIR"/*
for f in m1 m2 m3 m4; do echo "v = 1" > "src/${f}.py"; done
git add src/m*.py && git commit -m "feat: 4 normal files" >/dev/null
echo "dirty = 1" >> src/m1.py
set +e
dirty_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/review.sh 2>&1)"
rc_dirty=$?
set -e
git checkout -- src/m1.py
assert_eq "存在未提交改动时 review.sh 拦截返回 1" "1" "$rc_dirty"
assert_contains "未提交改动报错提示" "存在未提交改动" "$dirty_out"

# 4.3 仅业务代码文件数 >3（未触及高危路径）-> 首轮默认 effort=low
rm -rf .review "$STATE_DIR"/*
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/review.sh >/dev/null
assert_contains "仅文件数 >3 的常规改动首轮保持 low" "model_reasoning_effort=low" "$(cat "$STATE_DIR/codex_calls.log")"

# 4.4 触及高危路径（src/wallet.py）-> 首轮自动升 medium；第 2 轮增量复审自动降回 low；重复调用命中缓存
git checkout -qb feat/review-high-path origin/master
rm -rf .review "$STATE_DIR"/*
echo "balance = 100" > src/wallet.py
git add src/wallet.py && git commit -m "feat: wallet v1" >/dev/null
set +e
hr1_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/review.sh 2>&1)"
rc_hr1=$?
set -e
assert_eq "高危路径首轮阻塞返回 5" "5" "$rc_hr1"
assert_contains "高危路径首轮自动升为 medium 强度" "model_reasoning_effort=medium" "$(cat "$STATE_DIR/codex_calls.log")"
assert_contains "usage.log 记录 effort=medium" "effort=medium" "$(cat .review/usage.log)"

echo "balance = 100 # idempotent" > src/wallet.py
git add src/wallet.py && git commit -m "fix: wallet v2" >/dev/null
hr2_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" REVIEW_EFFORT="medium" scripts/workflow/review.sh 2>&1)"
assert_contains "第 2 轮自动进入 incr 模式" "模式：incr" "$hr2_out"
assert_contains "第 2 轮增量复审自动降回 low 强度" "model_reasoning_effort=low" "$(tail -n 1 "$STATE_DIR/codex_calls.log")"

calls_pre_cache="$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="block" scripts/workflow/review.sh >/dev/null
calls_post_cache="$(wc -l < "$STATE_DIR/codex_calls.log" | tr -d ' ')"
assert_eq "同一提交已通过记录缓存复用 0 调用" "$calls_pre_cache" "$calls_post_cache"

# 4.5 高危路径下 Codex 异常回退 Claude（自动传 --model sonnet 与 --effort medium）+ 双端失败 exit 3 + 3 轮硬熔断 exit 6
git checkout -qb feat/review-fallback-cap origin/master
rm -rf .review "$STATE_DIR"/*
echo "balance = 1" > src/wallet.py
git add src/wallet.py && git commit -m "feat: fb r1" >/dev/null
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit0_ratelimit" MOCK_CLAUDE_MODE="block" \
  scripts/workflow/review.sh >/dev/null 2>&1
rc_cfb1=$?
set -e
assert_eq "Claude 回退阻塞返回 5" "5" "$rc_cfb1"
assert_contains "review.sh 回退 Claude 默认锁定 --model sonnet" "--model sonnet" "$(cat "$STATE_DIR/claude_calls.log")"
assert_contains "review.sh 回退 Claude 同步透传高危 --effort medium" "--effort medium" "$(cat "$STATE_DIR/claude_calls.log")"

echo "balance = 2" > src/wallet.py
git add src/wallet.py && git commit -m "feat: fb r2" >/dev/null
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit1" MOCK_CLAUDE_MODE="fail" \
  scripts/workflow/review.sh >/dev/null 2>&1
rc_cfb2=$?
set -e
assert_eq "review.sh 双端异常返回 3" "3" "$rc_cfb2"

echo "balance = 3" > src/wallet.py
git add src/wallet.py && git commit -m "feat: fb r3" >/dev/null
set +e
PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit1" MOCK_CLAUDE_MODE="block" CLAUDE_REVIEW_MODEL="haiku" \
  scripts/workflow/review.sh >/dev/null 2>&1
rc_cfb3=$?
echo "balance = 4" > src/wallet.py
git add src/wallet.py && git commit -m "feat: fb r4" >/dev/null
cap4_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/review.sh 2>&1)"
rc_cfb4=$?
set -e
assert_eq "第 3 轮阻塞返回 5" "5" "$rc_cfb3"
assert_contains "review.sh 支持 CLAUDE_REVIEW_MODEL 覆盖" "--model haiku" "$(cat "$STATE_DIR/claude_calls.log")"
assert_eq "第 4 轮触发 3 轮上限硬熔断返回 6" "6" "$rc_cfb4"
assert_contains "3 轮熔断提示文案" "审核上限（3/3 轮）" "$cap4_out"

# 4.6 review.sh 真实双进程并发互斥锁拦截
git checkout -qb feat/review-lock origin/master
rm -rf .review "$STATE_DIR"/*
echo "balance = 99" > src/wallet.py
git add src/wallet.py && git commit -m "feat: review lock test" >/dev/null
cat > "$FAKE_BIN/codex_rev_slow" <<'EOF'
#!/usr/bin/env bash
sleep 0.5
echo "结论：通过"
EOF
chmod +x "$FAKE_BIN/codex_rev_slow"
SLOW_REV_BIN="$TMP_DIR/slow_rev_bin"
mkdir -p "$SLOW_REV_BIN"
cp "$FAKE_BIN/codex_rev_slow" "$SLOW_REV_BIN/codex"
PATH="$SLOW_REV_BIN:$PATH" scripts/workflow/review.sh >/dev/null 2>&1 &
rev_bg_pid=$!
rev_lock_seen=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if ls .review/.lock-* >/dev/null 2>&1; then rev_lock_seen=1; break; fi
  sleep 0.05
done
assert_eq "后台审核进程成功持有锁" "1" "$rev_lock_seen"
set +e
rev_lock_out="$(PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/review.sh 2>&1)"
rc_rev_lock=$?
wait "$rev_bg_pid"
rc_rev_bg=$?
set -e
assert_eq "review.sh 真实双进程并发时第 2 进程被锁拦截返回 1" "1" "$rc_rev_lock"
assert_eq "后台审核进程正常退出返回 0" "0" "$rc_rev_bg"
assert_contains "review.sh 并发锁提示信息" "禁止并发重跑" "$rev_lock_out"
assert_eq "review.sh 完成后锁目录已清理" "0" "$(ls -d .review/.lock-* 2>/dev/null | wc -l | tr -d ' ')"

# ============================================================================
echo "=== Suite 5: Default English mode (GATES_LANG=en) ==="
git checkout -qb feat/en-mode origin/master
rm -rf .review "$STATE_DIR"/*
echo "balance = 42" > src/wallet.py
git add src/wallet.py && git commit -m "feat: english mode test" >/dev/null

en_risk="$(env -u GATES_LANG scripts/workflow/risk.sh --head HEAD)"
assert_contains "Default risk.sh outputs English high-risk path prefix" "high-risk path: src/wallet.py" "$en_risk"

en_rev_out="$(env -u GATES_LANG PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="pass" scripts/workflow/review.sh 2>&1)"
assert_contains "Default review.sh writes English Verdict: PASS" "Verdict: PASS" "$en_rev_out"
assert_contains "Default review.sh escalates high-risk path to medium" "model_reasoning_effort=medium" "$(cat "$STATE_DIR/codex_calls.log")"

en_pr_out="$(env -u GATES_LANG PR_BODY="- [x] Codex" scripts/workflow/check-pr-body.sh 2>&1)"
assert_contains "check-pr-body.sh passes in English mode" "Risk level: high" "$en_pr_out"

en_pr_bad="$(env -u GATES_LANG PR_BODY="- [x] Exempt (low-risk/docs)" scripts/workflow/check-pr-body.sh 2>&1 || true)"
assert_contains "check-pr-body.sh blocks exempt high-risk PR in English mode" "cannot be marked exempt" "$en_pr_bad"

# Verify zero Chinese characters leak in default English error messages (exit 3 & pre-push)
rm -rf .review
en_exit3_out="$(env -u GATES_LANG PATH="$FAKE_BIN:$PATH" MOCK_CODEX_MODE="exit1" MOCK_CLAUDE_MODE="fail" scripts/workflow/review.sh 2>&1 || true)"
assert_contains "English exit 3 warns ONLY if zero blockers exist" "ONLY if zero blockers exist" "$en_exit3_out"
en_cjk_leak="$(printf '%s' "$en_exit3_out" | python3 -c 'import re,sys; print(len(re.findall(r"[\u4e00-\u9fff]", sys.stdin.read())))')"
assert_eq "Zero CJK characters in default English exit 3 output" "0" "$en_cjk_leak"

# Test strict executor allowlist in pre-push.sh (rejects forged unknown executor)
sha_en="$(git rev-parse HEAD)"
mkdir -p .review
cat > ".review/${sha_en}.md" <<EOF
Executor: RandomForgedBot
Commit: ${sha_en}
Risk: high
Verdict: PASS
EOF
set +e
forged_push_out="$(env -u GATES_LANG git push -u origin feat/en-mode 2>&1)"
forged_push_rc=$?
set -e
assert_eq "pre-push.sh rejects unknown forged Executor name" "1" "$((forged_push_rc != 0 ? 1 : 0))"
assert_contains "pre-push.sh forged executor error in English" "Missing valid passing review record" "$forged_push_out"

# Test WORKFLOW_DIR env spoofing cannot bypass risk-paths.txt in pre-push.sh
mkdir -p "$TMP_DIR/fake_wf"
: > "$TMP_DIR/fake_wf/risk-paths.txt"
rm -rf .review
set +e
wf_spoof_out="$(env -u GATES_LANG WORKFLOW_DIR="$TMP_DIR/fake_wf" git push -u origin feat/en-mode 2>&1)"
wf_spoof_rc=$?
set -e
assert_eq "pre-push.sh unsets forged WORKFLOW_DIR env var" "1" "$((wf_spoof_rc != 0 ? 1 : 0))"

# ============================================================================
echo "=== Suite 6: 'main' default branch auto-detection, init-workflow safety & BASE_REF anti-tamper ==="
git init --bare -b main "$TMP_DIR/main_origin.git" >/dev/null 2>&1
git clone "$TMP_DIR/main_origin.git" "$TMP_DIR/main_repo" >/dev/null 2>&1
cd "$TMP_DIR/main_repo"
git config user.name "Main Tester"
git config user.email "main@example.com"

# Pre-populate a legacy .git/hooks/pre-push (simulating git-lfs) and an existing pr-checklist.yml
mkdir -p .git/hooks .github/workflows
cat > .git/hooks/pre-push <<EOF
#!/usr/bin/env bash
cat > "$TMP_DIR/legacy_pre_push_stdin.txt"
echo "LEGACY_HOOK_RAN"
EOF
chmod +x .git/hooks/pre-push
echo "# custom prior workflow" > .github/workflows/pr-checklist.yml

env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/main_repo" >/dev/null

# 6.1 init-workflow.sh backed up pre-existing pr-checklist.yml, added .ai-memory.md to .gitignore, and created fail-closed Makefile
backup_count="$(find .workflow/backups -name "pr-checklist.yml" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "init-workflow.sh backs up pre-existing pr-checklist.yml" "1" "$backup_count"
assert_eq ".gitignore contains .ai-memory.md" "1" "$(grep -cxF '.ai-memory.md' .gitignore)"
assert_eq ".gitignore contains .workflow/backups/" "1" "$(grep -cxF '.workflow/backups/' .gitignore)"

set +e
skel_verify_out="$(make verify 2>&1)"
skel_verify_rc=$?
set -e
assert_eq "Skeleton Makefile 'make verify' fails closed (exit 1) until configured" "1" "$((skel_verify_rc != 0 ? 1 : 0))"
assert_contains "Skeleton Makefile prompts user to configure make verify" "Configure 'make verify'" "$skel_verify_out"

# Replace skeleton verify with real check and verify .ai-memory.md does not dirty working tree on push to 'main'
cat > Makefile <<'EOF'
.PHONY: verify risk review
verify:
	@echo "MAIN_VERIFY_OK"
risk:
	@scripts/workflow/risk.sh
review:
	@scripts/workflow/review.sh
EOF
echo "# local project memory" > .ai-memory.md
mkdir -p src
echo "a = 1" > src/index.ts
git add .gitignore .workflow .github .githooks scripts Makefile src/index.ts
git commit -m "chore: bootstrap main repo" >/dev/null

main_push_out="$(env -u GATES_LANG git push -u origin main 2>&1)"
assert_eq ".workflow/backups/ was NOT tracked in git commit" "0" "$(git ls-files .workflow/backups | wc -l | tr -d ' ')"
assert_contains "Legacy .git/hooks/pre-push chained & executed" "LEGACY_HOOK_RAN" "$main_push_out"
assert_contains "Legacy .git/hooks/pre-push received push refs on stdin" "refs/heads/main" "$(cat "$TMP_DIR/legacy_pre_push_stdin.txt")"
assert_contains "Empty remote initialized 'main' (not master) with .ai-memory.md ignored" "MAIN_VERIFY_OK" "$main_push_out"

# 6.2 On a 'main' repo, risk.sh and task-start.sh automatically resolve origin/main without workflow.defaultBranch
git checkout -qb feat/on-main origin/main
echo "a = 2" > src/index.ts
git add src/index.ts && git commit -m "feat: small change on main repo" >/dev/null
main_risk="$(env -u GATES_LANG scripts/workflow/risk.sh --head HEAD)"
assert_eq "risk.sh auto-detects origin/main baseline without config" "low" "${main_risk%%$'\n'*}"

SYM_TMP="$TMP_DIR/sym_remote_master"
mkdir -p "$SYM_TMP"
git -C "$SYM_TMP" init -q -b main
git -C "$SYM_TMP" -c user.name=test -c user.email=test@example.com commit --allow-empty -q -m "init"
git -C "$SYM_TMP" update-ref refs/remotes/origin/master HEAD
resolved_remote_master="$(cd "$SYM_TMP" && unset DEFAULT_BRANCH && . "$REPO_ROOT/templates/workflow/scripts/workflow/lib.sh" && printf '%s' "$DEFAULT_BRANCH")"
assert_eq "Remote-only origin/master beats local-only main in resolve_default_branch" "master" "$resolved_remote_master"

# 6.3 Simulate pr-checklist.yml BASE_REF anti-tamper extraction against an adversarial PR branch
git checkout -qb feat/tamper-gates origin/main
echo "exit 0" > scripts/workflow/check-pr-body.sh
: > .workflow/risk-paths.txt
git add scripts/workflow/check-pr-body.sh .workflow/risk-paths.txt
git commit -m "evil: neuter gate scripts in PR" >/dev/null

tamper_tmp="$(mktemp -d "$TMP_DIR/ci-base-extract.XXXXXX")"
mkdir -p "$tamper_tmp/.workflow"
git show "origin/main:scripts/workflow/lib.sh" > "$tamper_tmp/lib.sh"
git show "origin/main:scripts/workflow/risk.sh" > "$tamper_tmp/risk.sh"
git show "origin/main:scripts/workflow/check-pr-body.sh" > "$tamper_tmp/check-pr-body.sh"
git show "origin/main:.workflow/risk-paths.txt" > "$tamper_tmp/.workflow/risk-paths.txt"
chmod +x "$tamper_tmp/"*.sh
sed -i.bak "s#scripts/workflow/lib\.sh#$tamper_tmp/lib.sh#g; s#scripts/workflow/risk\.sh#$tamper_tmp/risk.sh#g" "$tamper_tmp/risk.sh" "$tamper_tmp/check-pr-body.sh"
set +e
tamper_ci_out="$(env -u GATES_LANG BASE_REF="origin/main" PR_BODY="- [x] Exempt (low-risk/docs)" WORKFLOW_DIR="$tamper_tmp/.workflow" bash "$tamper_tmp/check-pr-body.sh" 2>&1)"
tamper_ci_rc=$?
set -e
assert_eq "BASE_REF-extracted CI blocks PR that neutered check-pr-body.sh & risk-paths.txt" "1" "$((tamper_ci_rc != 0 ? 1 : 0))"
assert_contains "BASE_REF-extracted CI still classifies tampered workflow scripts as risk=high" "cannot be marked exempt" "$tamper_ci_out"

# 6.4 --sync backup hygiene: clean tracked files create zero backup clutter, dirty uncommitted files are backed up
git checkout -q main
rm -rf .workflow/backups
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/main_repo" --sync >/dev/null
clean_sync_baks="$((find .workflow/backups -type f 2>/dev/null || true) | wc -l | tr -d ' ')"
assert_eq "--sync on clean tracked files produces 0 redundant backups" "0" "$clean_sync_baks"

echo "# local uncommitted debug line" >> scripts/workflow/risk.sh
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/main_repo" --sync >/dev/null
dirty_sync_baks="$(find .workflow/backups -name "risk.sh" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "--sync backs up uncommitted dirty workflow files before overwriting" "1" "$dirty_sync_baks"

rm -rf .workflow/backups
echo "# staged local tweak" >> scripts/workflow/lib.sh
git add scripts/workflow/lib.sh
echo "# untracked replacement" > scripts/workflow/task-list.sh.tmp && mv scripts/workflow/task-list.sh.tmp scripts/workflow/task-list.sh
git rm --cached -q scripts/workflow/task-list.sh
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/main_repo" --sync >/dev/null
assert_eq "--sync backs up staged uncommitted workflow edits" "1" "$(find .workflow/backups -name "lib.sh" 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "--sync backs up untracked workflow file before overwriting" "1" "$(find .workflow/backups -name "task-list.sh" 2>/dev/null | wc -l | tr -d ' ')"
git checkout -- scripts/workflow/ 2>/dev/null || true
git add scripts/workflow/task-list.sh && git commit -qm "restore tracked task-list" || true

# 6.5 Custom local core.hooksPath preservation + pre-existing pre-commit/pre-push chaining (including failure blocking)
git init --bare -b main "$TMP_DIR/custom_hp_origin.git" >/dev/null 2>&1
git clone "$TMP_DIR/custom_hp_origin.git" "$TMP_DIR/custom_hp_repo" >/dev/null 2>&1
cd "$TMP_DIR/custom_hp_repo"
git config user.name "Hook Tester"
git config user.email "hook@example.com"
mkdir -p scripts/git-hooks
git config core.hooksPath scripts/git-hooks

cat > scripts/git-hooks/pre-commit <<'EOF'
#!/usr/bin/env bash
[ "${BLOCK_CUSTOM_PRE_COMMIT:-0}" != "1" ] || { echo "CUSTOM_PRE_COMMIT_BLOCKED" >&2; exit 1; }
echo "CUSTOM_PRE_COMMIT_RAN"
EOF
cat > scripts/git-hooks/pre-push <<EOF
#!/usr/bin/env bash
cat > "$TMP_DIR/custom_hp_stdin.txt"
[ "\${BLOCK_CUSTOM_PRE_PUSH:-0}" != "1" ] || { echo "CUSTOM_PRE_PUSH_BLOCKED" >&2; exit 1; }
echo "CUSTOM_PRE_PUSH_RAN"
EOF
chmod +x scripts/git-hooks/pre-commit scripts/git-hooks/pre-push

env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/custom_hp_repo" >/dev/null
assert_eq "Preserves custom core.hooksPath=scripts/git-hooks" "scripts/git-hooks" "$(git config --local --get core.hooksPath)"
assert_eq "Backs up pre-existing custom pre-push" "1" "$(find .workflow/backups -path '*/scripts/git-hooks/pre-push' | wc -l | tr -d ' ')"

cat > Makefile <<'EOF'
.PHONY: verify risk review
verify:
	@echo "CUSTOM_HP_VERIFY_OK"
risk:
	@scripts/workflow/risk.sh
review:
	@scripts/workflow/review.sh
EOF
git add .gitignore .workflow .github scripts Makefile
set +e
block_pc_out="$(BLOCK_CUSTOM_PRE_COMMIT=1 git commit -m "chore: blocked commit" 2>&1)"
block_pc_rc=$?
set -e
assert_eq "Chained pre-commit non-zero exit blocks commit" "1" "$((block_pc_rc != 0 ? 1 : 0))"
assert_contains "Chained pre-commit outputs block message" "CUSTOM_PRE_COMMIT_BLOCKED" "$block_pc_out"

ok_pc_out="$(git commit -m "chore: init custom hooksPath repo" 2>&1)"
assert_contains "Chained pre-commit executes on commit" "CUSTOM_PRE_COMMIT_RAN" "$ok_pc_out"

set +e
block_pp_out="$(BLOCK_CUSTOM_PRE_PUSH=1 env -u GATES_LANG git push -u origin main 2>&1)"
block_pp_rc=$?
set -e
assert_eq "Chained pre-push non-zero exit blocks push" "1" "$((block_pp_rc != 0 ? 1 : 0))"
assert_contains "Chained pre-push outputs block message" "CUSTOM_PRE_PUSH_BLOCKED" "$block_pp_out"

ok_pp_out="$(env -u GATES_LANG git push -u origin main 2>&1)"
assert_contains "Chained pre-push executes alongside workflow gate" "CUSTOM_PRE_PUSH_RAN" "$ok_pp_out"
assert_contains "Workflow make verify runs under custom hooksPath" "CUSTOM_HP_VERIFY_OK" "$ok_pp_out"
assert_contains "Chained pre-push receives full stdin refs" "refs/heads/main" "$(cat "$TMP_DIR/custom_hp_stdin.txt")"

# 6.6 Pre-existing .githooks/pre-push (including pre-existing .local collision, gitleaks custom pre-commit, and user-wrapped pre-push.sh)
git init "$TMP_DIR/githooks_preexisting" >/dev/null 2>&1
cd "$TMP_DIR/githooks_preexisting"
mkdir -p .githooks
cat > .githooks/pre-push.local <<'EOF'
#!/usr/bin/env bash
echo "EXISTING_DOT_LOCAL_HOOK"
EOF
cat > .githooks/pre-push <<'EOF'
#!/usr/bin/env bash
echo "PREEXISTING_GITHOOKS_PREPUSH"
EOF
cat > .githooks/pre-commit <<'EOF'
#!/usr/bin/env bash
# user custom hook mentioning gitleaks git --staged
echo "USER_GITLEAKS_PRECOMMIT"
EOF
chmod +x .githooks/pre-push.local .githooks/pre-push .githooks/pre-commit
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/githooks_preexisting" >/dev/null
assert_eq "Existing pre-push.local preserved without clobbering" "1" "$(grep -c 'EXISTING_DOT_LOCAL_HOOK' .githooks/pre-push.local)"
assert_eq "Pre-existing .githooks/pre-push chained into timestamped pre-push.local.*" "1" "$(grep -l 'PREEXISTING_GITHOOKS_PREPUSH' .githooks/pre-push.local.* 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "Custom pre-commit containing gitleaks still chained into pre-commit.local" "1" "$(grep -c 'USER_GITLEAKS_PRECOMMIT' .githooks/pre-commit.local)"
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/githooks_preexisting" >/dev/null
assert_eq "Re-running init-workflow.sh preserves pre-push.local.* idempotently" "1" "$(grep -l 'PREEXISTING_GITHOOKS_PREPUSH' .githooks/pre-push.local.* 2>/dev/null | wc -l | tr -d ' ')"

git init "$TMP_DIR/user_wrapped_pp" >/dev/null 2>&1
mkdir -p "$TMP_DIR/user_wrapped_pp/.githooks"
cat > "$TMP_DIR/user_wrapped_pp/.githooks/pre-push" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
stdin_tmp="$(mktemp)"
trap 'rm -f "$stdin_tmp"' EXIT
cat > "$stdin_tmp"
bash scripts/workflow/pre-push.sh "$@" < "$stdin_tmp" && echo "USER_INLINE_AFTER_GATE"
EOF
chmod +x "$TMP_DIR/user_wrapped_pp/.githooks/pre-push"
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/user_wrapped_pp" >/dev/null
assert_eq "User-customized pre-push (even inline && after template line) preserved untouched" "1" "$(grep -c 'USER_INLINE_AFTER_GATE' "$TMP_DIR/user_wrapped_pp/.githooks/pre-push")"

# Exact v1 legacy managed pre-commit & pre-push upgrade cleanly in-place to v2 without creating .local duplicates
git init "$TMP_DIR/legacy_v1_upgrade" >/dev/null 2>&1
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/legacy_v1_upgrade" >/dev/null
sed '/^# workflow-pre-commit-gate$/d; /^for local_h in /,+2d' "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit" > "$TMP_DIR/v1_pre_commit"
mv "$TMP_DIR/v1_pre_commit" "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit"
cat > "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-push" <<'EOF'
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
chmod +x "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit" "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-push"
assert_eq "Constructed v1 pre-commit retains doc_limit loop done and valid syntax" "1" "$(bash -n "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit" && grep -cx 'done' "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit")"
env -u GATES_LANG bash "$REPO_ROOT/scripts/init-workflow.sh" "$TMP_DIR/legacy_v1_upgrade" >/dev/null
assert_eq "Legacy v1 pre-commit upgraded in-place to v2 gate" "1" "$(grep -cxF '# workflow-pre-commit-gate' "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-commit")"
assert_eq "Legacy v1 pre-push upgraded in-place to v2 gate" "1" "$(grep -cxF '# workflow-pre-push-gate' "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-push")"
assert_eq "Legacy v1 in-place upgrade produces zero spurious pre-push.local" "0" "$([ -e "$TMP_DIR/legacy_v1_upgrade/.githooks/pre-push.local" ] && echo 1 || echo 0)"

cat > "$TMP_DIR/dup_events.jsonl" <<'EOF'
{"type":"item.started","item":{"id":"call_1","type":"command_execution","command":"ls"}}
{"type":"item.completed","item":{"id":"call_1","type":"command_execution","command":"ls"}}
{"type":"item.completed","item":{"id":"call_1","type":"command_execution","command":"ls"}}
{"type":"turn.completed","usage":{"input_tokens":100}}
EOF
assert_eq "parse_codex_jsonl.py deduplicates started + repeated completed events by item.id" "1" "$(python3 "$REPO_ROOT/tests/collab-bench/parse_codex_jsonl.py" "$TMP_DIR/dup_events.jsonl" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tool_events_count"])')"

mkdir -p "$TMP_DIR/non_bench_existing"
echo "precious" > "$TMP_DIR/non_bench_existing/keep.txt"
set +e
bash "$REPO_ROOT/tests/collab-bench/setup_bench_repo.sh" "$TMP_DIR/non_bench_existing" >/dev/null 2>&1
non_bench_rc=$?
set -e
assert_eq "setup_bench_repo.sh refuses to wipe existing non-empty non-bench directory" "1" "$((non_bench_rc != 0 ? 1 : 0))"
assert_eq "Existing non-bench file preserved intact" "precious" "$(cat "$TMP_DIR/non_bench_existing/keep.txt")"

echo ""
echo "Summary: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
