# dotagents

### 省额度、防漂移的多 CLI AI 编程工程底座（Multi-CLI Engineering Harness）

**面向 Codex、Claude Code 与 Google Antigravity (`agy`) 的统一技能总线、防漂移规则同步、fail-closed 机器门禁与高信噪比双层记忆体系。**

[![Test Suites](https://img.shields.io/badge/tests-200%2B_assertions_passing-brightgreen)](#生产级全路径单测)
[![Runtime Dependencies](https://img.shields.io/badge/dependencies-0_(Bash_%2B_Git)-blue)](#60-秒快速上手)
[![Supported CLIs](https://img.shields.io/badge/CLIs-Codex_%7C_Claude_Code_%7C_Antigravity-purple)](#支柱-1--三端统一规则与技能总线)
[![i18n](https://img.shields.io/badge/GATES__LANG-en_%7C_zh-orange)](#中英双语门禁切换gates_lang)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](./LICENSE)

[**English**](./README.md) | [**简体中文**](./README.zh-CN.md)

---

## 纯提示词 `AGENTS.md` vs. `dotagents` 工程底座

同时使用 2～3 个 AI 编程 CLI 能实现极高质量的“异构交叉审核”，但很快就会撞上四大痛点：三端规则各自漂移、重叠 Skill 每轮吃掉上万常驻 Token、审核 Agent 自由翻仓三次对话烧穿 5 小时配额池、以及长对话 `/compact` 后把红线忘得一干二净。

| 核心痛点 | 传统“纯写提示词 / 手工双 CLI” | `dotagents` 工程底座 |
| :--- | :--- | :--- |
| **三端规则与技能漂移** | 在 `AGENTS.md`、`CLAUDE.md`、`~/.codex/` 手工复制粘贴；技能装三遍且互相抢触发 | **`core.md` 单一真源**（`pre-commit` 硬拦漂移）+ **一处编写三端软链总线** + `skills.lock` SHA-256 锁版补丁 + 低频 Skill 物理冷归档 |
| **外审自由翻仓烧穿额度** | 审核 Agent 在仓库自由搜文件，单次方案审核吞掉 `52k+` 输入 Token | **`design-review.sh` 摘要门禁**（硬限 `≤120 行 / 6KB`）实测省流 **69.7%**；**`risk.sh` 仅在命中高危路径时首轮升 `medium`** |
| **无限挑刺“挤牙膏”与死循环** | 第 2～5 轮重读全量 diff 不断挑新刺；子 Agent 遇报错自动循环重试烧干配额 | **第 2 轮起自动切增量 Diff**（强制降 `low`，禁对未改代码挑新刺；未改重跑 0 调用拦截）+ **2/3 轮硬熔断** + 原子互斥锁 |
| **`exit 0` 限流文本“假通过”** | `codex \|\| claude` 在遇到 `exit 0` 限流提示或自由闲聊时出现 **67% 假通过率** | **首行正则严格锚定结论** + 指纹绑定 `.review/<sha>.md` + `Codex -> Claude (锁 --model sonnet)` 确定性回退 |
| **门禁绕过与跨会话失忆** | `/compact` 后忘规则、Agent 在 PR 里顺手改弱门禁脚本、或抓全量日志塞爆上下文 | **fail-closed `pre-push.sh`**（无视伪造 `DEFAULT_BRANCH`）+ **从 `$BASE_REF` 基线提取裁判脚本的防篡改 CI** + **高门槛双层 `.ai-memory.md`** |

---

## 全景架构：黄金四支柱

```mermaid
flowchart TD
    subgraph P1["1. 三端统一控制平面 (Control Plane)"]
        CORE["core.md (公共红线真源)"] -->|"sync-core.sh + pre-commit 拦截漂移"| RULES["agy/AGENTS.md  |  CLAUDE.md  |  codex/AGENTS.md"]
        SBUS["skills/* + codex/skills.lock (SHA-256 锁版与补丁)"] -->|"install.sh 一键软链"| TARGETS["~/.gemini  |  ~/.claude  |  ~/.codex"]
        ARCH["skill-archive.py"] -->|"物理冷归档低频重叠技能"| SAVETOK["消除常驻系统提示词噪音"]
    end

    subgraph P2["2. 省额度防伪机器门禁 (Per Repo)"]
        WT["task-start.sh (独立 Git Worktree)"] --> RISK["risk.sh (自动剔除文档、单测与 10 种 lockfile)"]
        RISK -->|"none / low (<=3 业务文件)"| EXEMPT["免付费外审"]
        RISK -->|"high (>3 文件或命中 risk-paths.txt)"| REV["review.sh / design-review.sh (原子互斥锁)"]
        REV -->|"首轮命中高危路径"| MED["Codex effort=medium"]
        REV -->|"普通多文件 或 第 2+ 轮增量 diff"| LOW["Codex effort=low"]
        MED & LOW -->|"非零退出 或 缺失首行标准结论"| FB["Claude Code 回退 (锁 --model sonnet)"]
        MED & LOW & FB -->|"结论通过 + Commit/摘要 SHA 指纹"| REC[".review/sha.md + usage.log"]
    end

    subgraph P3["3. 推送拦截、防篡改 CI 与安全收尾"]
        EXEMPT & REC --> PUSH["pre-push.sh (Fail-Closed + make verify)"]
        PUSH --> CI["pr-checklist.yml (从 BASE_REF 提取受信任脚本校验)"]
        CI --> FIN["task-finish.sh (7 道安全核验 + force-with-lease) -> metrics.csv"]
    end

    subgraph P4["4. 双层共享记忆与开箱即用技能"]
        MEM["~/.ai-memory/MEMORY.md + ./.ai-memory.md"] <-->|"hooks/_forward_local + 20 分钟 post-commit 提醒"| FIN
        UI["5 款内置技能: 六层架构评审 / 资金内控 / 零依赖安全扫描 / UI 布局 / 派单"] -.-> WT
    end
```

---

## 真实终端运行实录

```text
$ export GATES_LANG=zh   # 默认英文 (en)，设 zh 即切换全中文提示与审核报告
$ make review
🔍 开始第 1/3 轮审核（模式：full，diff：84 行 / 3120 字节，强度：medium）
   [Codex 限流返回 exit 0 无结论文本 -> 自动回退至 Claude Code (--model sonnet)]
审核执行方：Claude Code（Codex 回退）
提交：84cf5cc7f9102e4c1d88a30b7129ab44e091c123
风险：high
结论：阻塞
---
> 结论：阻塞
> - [阻断] src/wallet.py:69 — 退款接口缺少幂等键校验，并发重试会导致重复退费。
❌ 审核阻塞（第 1/3 轮）：修复后重新提交并复审

$ git commit -am "fix(wallet): 增加 idempotency_key 唯一约束"
[AI-MEMORY CHECK] 本次提交未更新 .ai-memory.md。若本轮含新拍板的业务口径 [DECISION] 或多轮排查的反直觉根因 [BUG]，请立即补记 1 行；常规改动无需处理。

$ make review
🔍 开始第 2/3 轮审核（模式：incr，diff：19 行 / 680 字节，强度：low）
审核执行方：Codex
提交：f7218e1b3ab47e808e9d8a512cad7eebf7589ed4
风险：high
结论：通过

$ DEFAULT_BRANCH=feat/wallet git push origin HEAD:master
❌ 高风险改动禁止直推 master，请走分支 + PR。判定依据：
   高危路径：src/wallet.py
```

---

## 基准实测：每一条规则都有实测数据支撑

我们在预埋了 **5 个核心硬伤**（架构设计阶段 `D1–D3` 共 3 个 + 代码实现阶段 `C1–C2` 共 2 个）及 **2 个命名/缺注释噪声干扰项** 的可复现靶场（[`tests/collab-bench/`](./tests/collab-bench/README.md)）上，直接采集 Codex CLI JSONL Token 账单做了严格对照测试（完整实验构造与逐轮 JSONL Token 分项账单见 [`docs/benchmark.md`](./docs/benchmark.md)）：

| 架构设计审核实验组（实验 1 & 2） | 审核端 Shell 调用 | 输入 Token | 耗时 | 设计硬伤检出 (`D1, D2`) | 隐蔽跨文件死锁 (`D3`) | 命名/注释噪声误报 |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **传统全文送审（`medium`，允许自由翻仓）** | 2 次 (`cat` + `python3`) | `52,184` | `61.3s` | **2 / 2** | **阻断** | `0` |
| **`design-review.sh`（`≤120 行`摘要单 + `low` + 仓内禁翻仓）** | **0 次** | **`15,787` (-69.7%)** | **`35.4s`** | **2 / 2** | **阻断** | **`0`** |
| **同一份摘要单切到 `-C /tmp/empty` 空目录运行** | 0 次 | `15,498` (-70.3%) | `37.7s` | 2 / 2 | **退化为“建议”** | `0` |

> *配套代码审核实验（`make review`，实验 4）另行检出实现阶段全部 `2 / 2` 个硬伤（`C1` 逐件退款精度尾差、`C2` 漏店员鉴权）且 `N1/N2` 零误报——**设计 + 代码全套 `5 / 5` 个预埋硬伤 100% 检出**。*

### 三条反直觉的实战结论
1. **“自由翻仓”才是额度暴涨头号元凶**：审核 Agent 仅仅执行 2 次终端探查，输入 Token 就从 `16.4k` 飙升至 **`52.2k`（3.2 倍）**；在大仓库翻 8～10 轮直接破 `200k`。由主 Agent 先提炼 `≤120 行` 摘要单并禁翻仓，**直省 69.7% Token 且检出率不降反稳**。
2. **千万不要去 `-C /tmp/empty` 空目录跑设计审核（证伪伪优化）**：系统提示词与全局宪法（`9,344` tokens）原本就 **100% 命中 Prompt Cache**；切空目录仅省下 **289 tokens（<2%）**，却丢掉了仓库根目录 `AGENTS.md` 的锁顺序护栏，导致真实死锁从 **【阻断】退化为【建议】**。
3. **绝不惩罚写单测的开发者**：早期按总文件数判高风险会导致“改 1 行代码 + 补 4 个单测文件 = 触发付费外审”。`risk.sh` 已内置剥离文档、`tests/`、`*.test.*`、`*.spec.*` 与 10 类 lockfile。

---

## 60 秒快速上手

**语言无关**：仅依赖 `bash`、`git` 与 `make`，适用于 TypeScript、Python、Go、Rust、Java 等任意代码仓。

### 用法 A：为任意业务仓库接入省流门禁

```bash
git clone https://github.com/yongf-dev/dotagents.git ~/dotagents

# 首次接入（自动生成薄配置 .workflow/* 与 .githooks/pre-push）
~/dotagents/scripts/init-workflow.sh /path/to/your-repo

# 日常升级：从唯一真源同步最新门禁脚本，不覆盖仓级配置与自定义 Makefile
~/dotagents/scripts/init-workflow.sh /path/to/your-repo --sync
```

在业务仓库内即可使用：

```bash
make risk                                              # 输出 none | low | high 及原因
scripts/workflow/design-review.sh docs/plan-digest.md  # <=120 行 / 6KB 架构方案审核门禁
make review                                            # 按风险自动分级的 Codex -> Claude 异构审核
```

### 用法 B：在本机启用三端统一规则与 Skill 总线

```bash
cd ~/dotagents
./install.sh --dry-run      # 安全预览所有软链与备份动作（绝不修改你的 settings.json 或 API Key）
./install.sh --with-hooks   # 一键软链三端宪法、skills/*、~/.ai-memory 及零遮蔽全局 Git 钩子
```

可选：安装 SHA-256 锁版第三方技能包（`superpowers` / `grill-me` / `ponytail` 含跨端兼容补丁）或物理冷归档低频重叠 Skill：

```bash
./codex/install-locked-skills.sh              # 安装至 Codex 并自动将子技能软链广播至 Antigravity 与 Claude
python3 scripts/skill-archive.py --cli all    # 默认 dry-run 预览三端可归档技能
python3 scripts/skill-archive.py --cli all --apply  # 移入 skills-archive/ 释放常驻上下文
```

---

## 四大支柱深度解析

### 支柱 1 · 三端统一规则与技能总线
- **`core.md` + `scripts/sync-core.sh` 防漂移同步**：三端保留各自专职定位（`agy/AGENTS.md` 分层调度、`CLAUDE.md` 单会话省流与插件互斥表、`codex/AGENTS.md` 异构评审协议），公共底线统一由 `core.md` 注入，`.githooks/pre-commit` 自动拦截任何单端手工改动。
- **`skills/*` 一处编写、三端软链生效**：放入含 `SKILL.md` 的目录执行 `./install.sh`，自动备份冲突旧文件并同时接入 `~/.gemini/config/skills/`、`~/.claude/skills/` 与 `~/.codex/skills/`。
- **`codex/skills.lock` SHA-256 锁版与补丁 + `skill-archive.py` 冷归档**：彻底解决非插件市场 CLI 的第三方技能版本漂移与常驻 Token 膨胀问题。
- **非侵入式安全设计**：建议的只读/测试预授权白名单独立存放在 [`examples/permissions-allowlist.json`](./examples/permissions-allowlist.json)，按需唤醒 CodeGraph 的省流钩子存放在 [`hooks/optional/codegraph-prompt-filter.sh`](./hooks/optional/codegraph-prompt-filter.sh)，**默认绝不暗改用户本机配置**。

### 支柱 2 · 省额度防伪机器门禁
- **`design-review.sh` & `review.sh`**：
  - 体积硬门槛（设计/专项体检单 `≤120 行 / 6KB`，代码 diff `≤2000 行`）；
  - `design-review.sh --mode audit` 支持专项功能/高危上线/全站 UI 体检方案查漏（独立 `audit-plan` 缓存与台账），先堵漏测盲区再开跑；
  - 首轮仅在命中 `.workflow/risk-paths.txt` 时自动升为 `effort=medium`，普通多文件与第 2+ 轮增量复审均保持 `effort=low`；
  - 未改重跑 0 调用拦截（`exit 1`）、原子目录互斥锁（`.review/.lock-*`）、硬熔断上限（设计 2 轮 / 代码 3 轮，`exit 6` 交人裁决）、`.review/usage.log` 完整台账。
- **`pre-push.sh` & 基线提取防自改的 `pr-checklist.yml`**：
  - 全套脚本通过 `lib.sh` 统一自动识别默认主干（`workflow.defaultBranch` → `origin/HEAD` → `main` / `master`），原生兼容 `main` 与 `master` 仓库；
  - `pre-push.sh` 入口强制 `unset DEFAULT_BRANCH`，交叉核验本地配置与远端 `HEAD` 符号引用（不一致或无法确认时 **fail-closed 拒绝推送**），拦截高危直推并核验 `.review/<sha>.md` 指纹、严格执行方白名单与 `make verify`；
  - `pr-checklist.yml` 在 CI 中通过 `git show "$BASE_REF:..."` **从目标主干提取受信任的裁判脚本与高危路径表到临时沙盒运行**，防止 Agent 在 PR 里篡改门禁脚本放自己过关；
  - **威胁模型边界说明**：`dotagents` 定位为 **AI Agent 工程约束底座**（防范本机/沙箱内 Agent 忘规则、跳审核、`exit 0` 限流假通过及顺手改弱门禁脚本），而非防范拥有仓库直推权限的人类恶意对抗（`--no-verify` 或手写本地 `.review/<sha>.md`）。`.review/<sha>.md` 保持 gitignore 以避免“提交后 commit SHA 改变”的死锁。由于 GitHub `pull_request` 事件执行的是 PR 分支合并后的 workflow YAML（在 YAML 内写自检 `exit 1` 既会被篡改 PR 一并删掉、又会卡死正常的 `--sync` 升级），请将 [`examples/CODEOWNERS`](./examples/CODEOWNERS) 复制为 `.github/CODEOWNERS` 并在 GitHub Branch Protection / Rulesets 中同时开启 `"Require review from Code Owners"` 与必过状态检查，从服务端强制要求人工审批 `/.github/workflows/` 变更。
- **供应链与 Dependabot 零代码检出自动合并（`gen-dependabot.sh` + [`examples/github-workflows/dependabot-auto-merge.yml`](./examples/github-workflows/dependabot-auto-merge.yml)）**：`init-workflow.sh` 自动扫描单仓/多包仓库的 `npm`、`pip`/`uv` 与 `github-actions` 生成 `.github/dependabot.yml`；可选接入 `dependabot-auto-merge.yml`（基于 `pull_request_target` 但**绝不 checkout 不可信 PR 代码**，仅读取 `dependabot/fetch-metadata@v3` 元数据，显式拦截 `github-actions`、`semver-major` 与核心框架/数据库驱动升级，强制核验 CI 绿灯并将审批与 squash 合并同时绑定至 `--match-head-commit "$HEAD_SHA"`）。

### 支柱 3 · 并行 Worktree、效能度量与开箱即用技能
- **多 Agent 并行生命周期（`task-start.sh` / `task-list.sh` / `task-finish.sh`）**：
  - `task-start.sh` 自动建立 `../<repo>-wt/<type>-<name>` 隔离目录并带防覆盖保护；
  - `task-finish.sh` 拒绝盲跑 `--delete-branch` 或 `-D`，严格核验 **7 项安全前提**（PR 已 `MERGED`、目标主干一致、worktree 干净、本地/远端 SHA 与 PR HEAD 一致、无下游依赖 PR、主仓干净可快进），再用 `--force-with-lease` 原子删远端分支。
- **D10 研发效能 CSV 台账（`record-metrics.sh`）**：合并收尾时通过 `fcntl.flock` 幂等记录风险级、审核执行方、审核轮数、真实首提 CI 通过率（核查首个 commit 的 check-runs）与返工提交数到 `.workflow/metrics.csv`，并支持 `--defects <n>` 事后原地回填线上缺陷数。
- **内置 5 款生产级零耦合技能**：
  - **`skills/layered-arch-review`**：自顶向下**六层架构与腐化评审**（`L1` 业务边界 → `L6` 工程基座）。先钉死设计不变量再查源码实证，默认自动逐层推进、仅遇业务拍板项才暂停，支持有条件回溯、防过度重构红线 + 死代码反证、异构终审与「先独立成轮输出完整报告，下轮再交互拍板」硬门禁。
  - **`skills/financial-control-audit`**：面向 POS / PMS / 计费 / ERP 的**财务与资金内控红队审计**。覆盖 7 大通用资金攻击面（旁路漏审批、拆单绕阈、钱箱交班作弊、非现金权益漏财、逆向账务与报损、黑名单单方放行、前后端审批闭环断裂）与 6 条横向必检线（自批、凭据重放、跨租户 IDOR、并发绕阈、重复退款幂等、账实恒等式），独立输出分级报告后逐项交互拍板并走 TDD 修复闭环。
  - **`skills/workspace-security-audit`**：**零外部依赖**防御性白盒安全扫描器（`scripts/audit-scan.mjs`，仅用 Node 18+ 内置模块，含 12 组单测）+ 在线威胁情报预检流程。内置 **Fail-Closed 退出码（`0/1/2/3`）**、OSV 公有源白名单（防内网包名泄露）、单仓/多仓自动发现，以及 AES-GCM `authTagLength`、JWT 算法钉死、Docker/Nginx/SQL/SSRF 等确定性静态规则。
  - **`skills/ui-layout-audit`**：**零外部依赖**真实浏览器多视口布局审计工具（基于 Node 22+ 原生 WebSocket 直连 macOS / Linux 本地 Chrome 或 Chromium CDP，免装 Playwright/Puppeteer）。一次扫描 `1440x900`、`1024x768`、`768x1024`、`390x844` 四个视口的 **7 类渲染硬伤**：单行按钮/表头折行、Canvas 实测输入框文字截断、祖先容器裁剪、元素包围盒重叠遮挡、弹窗底部掉出首屏、**表格列宽分摊畸形（`col_width_skew`）**及移动端触控热区过小。
  - **`skills/dispatch-templates`**：跨 CLI / 子 Agent 标准化「五要素」派单简报模板（`/feature`、`/bugfix`、`/high-risk-change`），锁死可写文件白名单与 `≤15 行` 证据回报上限。

### 支柱 4 · 双层高信噪比跨 CLI 记忆
- **砍掉高噪音自动抓日志**：仅保留 `~/.ai-memory/MEMORY.md`（跨项目长期偏好 `[PREF]` 与通用环境坑 `[BUG]`，`<100` 行）与项目根目录 `./.ai-memory.md`（顶部 10 行覆盖式 `[HANDOFF]` 现场交接 + 高门槛 `[DECISION]` / 多轮 `[BUG]`）。
- **零遮蔽全局 Git 钩子（`hooks/_forward_local` + `hooks/post-commit`）**：自动透传全部 13 个标准 Git 钩子到各仓库原有的本地 hooks（兼容普通仓与 `git worktree`，内置直接+间接双层防递归），并在 `.ai-memory.md` 超过 20 分钟未更新时输出单行物理提醒。

---

## 中英双语门禁切换（`GATES_LANG`）

所有核心门禁脚本与提醒钩子默认输出**英文**（`GATES_LANG=en`，开箱适配国际化团队），设置 `export GATES_LANG=zh` 即切换为**全中文**输出与审核 Prompt；中英文审核记录（`VERDICT: PASS` ↔ `结论：通过`）与 PR 勾选项完全双向兼容。

<details>
<summary><strong>仓级配置文件与环境变量速查表（点击展开）</strong></summary>

### 仓级 `.workflow/` 薄配置
- **`.workflow/risk-paths.txt`**（每行一条 ERE 正则）：
  ```text
  ^src/(auth|billing|migrations)/
  ^deploy/
  ^\.github/
  ^scripts/workflow/
  ```
- **`.workflow/review-rules.txt`**：注入到 `review.sh` 与 `design-review.sh` 的本仓核心业务不变量说明。
- **`.workflow/pr-checks.conf`**（4 列 TAB 分隔：`路径正则<TAB>勾选文案<TAB>跳过标记前缀<TAB>提示说明`）：
  ```text
  ^web/	浏览器实测已通过	未做浏览器实测	改动了 web/ 前端目录
  ```

### 环境变量总表

| 变量名 | 默认值 | 作用说明 |
| :--- | :--- | :--- |
| `GATES_LANG` | `en` | 门禁输出与审核 Prompt 语言（`en` 或 `zh`） |
| `CLAUDE_REVIEW_MODEL` | `sonnet` | `claude -p` 回退时锁定的模型别名（防止默认配置误烧 Opus） |
| `REVIEW_EFFORT` | 高危路径 `medium` / 其余 `low` | 显式覆盖 `review.sh` 首轮思考强度 |
| `REVIEW_EFFORT_INCR` | `low` | 显式覆盖 `review.sh` 第 2+ 轮增量复审思考强度 |
| `DESIGN_EFFORT` / `DESIGN_EFFORT_INCR` | `low` / `low` | `design-review.sh` 首轮 / 二轮增量思考强度 |
| `MAX_DESIGN_LINES` / `MAX_DESIGN_BYTES` | `120` / `6144` | 《设计审核单》行数与字节硬上限（`ALLOW_LARGE_DESIGN=1` 破例放行） |
| `MAX_DIFF_LINES` | `2000` | 代码审核 diff 行数硬上限（`ALLOW_LARGE_DIFF=1` 破例放行） |
| `MAX_DESIGN_ROUNDS` / `MAX_REVIEW_ROUNDS` | `2` / `3` | 单方案 / 单分支硬熔断轮次上限（`FORCE_REVIEW_LIMIT=1` 人工破例） |

</details>

---

## 生产级全路径单测

无需安装任何第三方测试框架，5 套独立测试套件（共 **200+ 条断言**）外加 [`tests/collab-bench/`](./tests/collab-bench/README.md) 基准复现靶场完整模拟限流回退、`exit 0` 异常文本、伪造 SHA/执行方审核文件、伪造 `DEFAULT_BRANCH` 环境变量、`main`/`master` 自动识别、`init-workflow.sh` 脏修改备份与自定义 `core.hooksPath`/`.githooks` 无损串接、`$BASE_REF` 基线防篡改提取、Dependabot 零检出自动合并护栏、`task-finish.sh` 7 道安全核验、双进程并发抢锁及 `flock` CSV 转义：

```bash
bash tests/test_workflow_gates.sh            # risk / design-review / review / pre-push / init-workflow / BASE_REF / 中英双语
bash tests/test_post_commit_hook.sh          # _forward_local 13 钩子透传 / worktree / 双重防递归
bash tests/test_task_worktree.sh             # task-start / task-list / task-finish 7 道安全核验（main & master）
bash tests/test_record_metrics.sh            # 首提 CI 检测 / --defects 原地回填 / flock 幂等去重 / RFC-4180 CSV 转义
bash tests/test_gen_dependabot.sh            # 多子包 dependabot.yml 自动生成与自动合并安全护栏校验
bash tests/collab-bench/run_exp3_fallback.sh # 0 额度故障回退靶场演练（3/3 准确回退 vs 传统管道 67% 假通过率）
```

## License

[MIT](./LICENSE)
