# dotagents

### The Quota-Aware Multi-CLI Engineering Harness

**Unified skill bus, drift-proof rules, fail-closed Git gates, and high-signal shared memory for Codex, Claude Code & Google Antigravity (`agy`).**

[![Test Suites](https://img.shields.io/badge/tests-200%2B_assertions_passing-brightgreen)](#tested-like-production)
[![Runtime Dependencies](https://img.shields.io/badge/dependencies-0_(Bash_%2B_Git)-blue)](#quick-start-60-seconds)
[![Supported CLIs](https://img.shields.io/badge/CLIs-Codex_%7C_Claude_Code_%7C_Antigravity-purple)](#pillar-1--unified-rules--skill-bus)
[![i18n](https://img.shields.io/badge/GATES__LANG-en_%7C_zh-orange)](#bilingual-gate-output-gates_lang)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](./LICENSE)

[**English**](./README.md) | [**简体中文**](./README.zh-CN.md)

---

## Prompt-Only `AGENTS.md` vs. `dotagents`

Running 2–3 AI coding CLIs side by side unlocks heterogeneous cross-checking—until your rules drift across files, overlapping skills eat 15k system-prompt tokens per turn, and unrestricted repo-roaming reviews burn your 5-hour quota in three prompts.

| Pain Point | Typical Prompt-Only Setup | `dotagents` Engineering Harness |
| :--- | :--- | :--- |
| **Rule & Skill Drift** | Copy-pasting rules across `AGENTS.md`, `CLAUDE.md`, `~/.codex/`; skills installed 3 times | **`core.md` single source of truth** (`pre-commit` drift blocker) + **1-command 3-CLI skill bus** + SHA-256 `skills.lock` + physical cold-archiver |
| **Quota Burn on Reviews** | Reviewer agent roams the repo freely (`52k+` input tokens per plan review) | **Digest-gated `design-review.sh`** (`<=120` lines / `6KB`) cuts input tokens by **69.7%**; **`risk.sh` tiering** escalates to `medium` *only* on high-risk paths |
| **Endless Review Nitpicking** | Round 2–5 re-reads full diff and invents new style blockers; subagents retry in loops | **Incremental diff re-review** (`mode=incr`, auto-downgraded to `low` effort, untouched code off-limits) + **2/3-round hard fuses** + atomic mutex locks |
| **Silent `exit 0` Fake Passes** | `codex \|\| claude` treats `exit 0` rate-limit messages or freeform chat as "passed" (**67% failure rate**) | **Strict line-1 regex verdict parser** + SHA-bound `.review/<sha>.md` + `Codex -> Claude (--model sonnet)` deterministic failover |
| **Bypassed Gates & Lost Context** | Agent forgets rules after `/compact`, edits gate scripts in its own PR, or dumps noisy session logs | **Fail-closed `pre-push.sh`** (ignores forged `DEFAULT_BRANCH`) + **baseline-extracted CI** (`git show $BASE_REF:...`) + **high-bar dual-layer `.ai-memory.md`** |

---

## Architecture: The 4 Pillars

```mermaid
flowchart TD
    subgraph P1["1. Unified Control Plane (dotagents)"]
        CORE["core.md (Shared Redlines)"] -->|"sync-core.sh + pre-commit check"| RULES["agy/AGENTS.md  |  CLAUDE.md  |  codex/AGENTS.md"]
        SBUS["skills/* + codex/skills.lock (SHA-256 + Patches)"] -->|"install.sh symlinks"| TARGETS["~/.gemini  |  ~/.claude  |  ~/.codex"]
        ARCH["skill-archive.py"] -->|"Cold-archive low-freq skills"| SAVETOK["Trim Always-On Prompt Noise"]
    end

    subgraph P2["2. Quota-Aware Fail-Closed Gates (Per Repo)"]
        WT["task-start.sh (Isolated Git Worktree)"] --> RISK["risk.sh (Ignores docs, tests & 10 lockfiles)"]
        RISK -->|"none / low (<=3 source files)"| EXEMPT["Skip Paid External Review"]
        RISK -->|"high (>3 files or risk-paths.txt)"| REV["review.sh / design-review.sh (Atomic Lock)"]
        REV -->|"High-risk path (Round 1)"| MED["Codex effort=medium"]
        REV -->|">3 normal files or Round 2+ incr diff"| LOW["Codex effort=low"]
        MED & LOW -->|"Non-zero exit OR missing line-1 verdict"| FB["Claude Code Fallback (--model sonnet)"]
        MED & LOW & FB -->|"Verdict: PASS + Commit/Digest SHA"| REC[".review/sha.md + usage.log"]
    end

    subgraph P3["3. Push, Anti-Tamper CI & Safe Finish"]
        EXEMPT & REC --> PUSH["pre-push.sh (Fail-Closed + make verify)"]
        PUSH --> CI["pr-checklist.yml (Runs trusted scripts from BASE_REF)"]
        CI --> FIN["task-finish.sh (7 Safety Checks + force-with-lease) -> metrics.csv"]
    end

    subgraph P4["4. Dual-Layer Shared Memory & Built-in Skills"]
        MEM["~/.ai-memory/MEMORY.md + ./.ai-memory.md"] <-->|"hooks/_forward_local + 20-min post-commit nudge"| FIN
        UI["5 Built-in Skills: layered-arch, financial-audit, security-scan, ui-layout, dispatch"] -.-> WT
    end
```

---

## What It Looks Like in the Terminal

```text
$ make review
🔍 Starting review round 1/3 (mode: full, diff: 84 lines / 3120 bytes, effort: medium)
   [Codex rate-limited (exit 0 without verdict) -> failing over to Claude Code (--model sonnet)]
Executor: Claude Code (Codex fallback)
Commit: 84cf5cc7f9102e4c1d88a30b7129ab44e091c123
Risk: high
Verdict: BLOCK
---
> VERDICT: BLOCK
> - [Blocker] src/wallet.py:69 — refund endpoint missing idempotency key check under concurrent retries.
❌ Review blocked (round 1/3): fix and re-commit before re-reviewing

$ git commit -am "fix(wallet): enforce idempotency_key unique constraint"
[AI-MEMORY CHECK] .ai-memory.md was not updated in this commit. If this turn introduced a [DECISION] or counter-intuitive [BUG], add 1 line now; ignore for routine changes.

$ make review
🔍 Starting review round 2/3 (mode: incr, diff: 19 lines / 680 bytes, effort: low)
Executor: Codex
Commit: f7218e1b3ab47e808e9d8a512cad7eebf7589ed4
Risk: high
Verdict: PASS

$ DEFAULT_BRANCH=feat/wallet git push origin HEAD:master
❌ Direct push of high-risk changes to master is blocked; use a branch + PR.
   high-risk path: src/wallet.py
```

---

## Empirical Benchmark: Why These Gates Exist

Every guardrail in `dotagents` was validated against an adversarial multi-CLI benchmark ([`tests/collab-bench/`](./tests/collab-bench/README.md), containing **5 planted hard bugs** — `D1–D3` in architecture design + `C1–C2` in code implementation — plus `2` style-noise traps) measured directly from Codex CLI JSONL token telemetry (full methodology & per-run token breakdown in [`docs/benchmark.md`](./docs/benchmark.md)):

| Architecture Review Configuration (Experiment 1 & 2) | Shell Calls by Reviewer | Input Tokens | Latency | Design Bugs (`D1, D2`) | Cross-File Deadlock (`D3`) | Style-Noise False Blocks |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Unrestricted Full Plan (`medium`, repo roaming)** | 2 (`cat` + `python3`) | `52,184` | `61.3s` | **2 / 2** | **Blocked** | `0` |
| **`design-review.sh` (`<=120L` digest, `low`, in-repo no-roam)** | **0** | **`15,787` (-69.7%)** | **`35.4s`** | **2 / 2** | **Blocked** | **`0`** |
| **Same digest run in `-C /tmp/empty` isolated dir** | 0 | `15,498` (-70.3%) | `37.7s` | 2 / 2 | **Downgraded to suggestion** | `0` |

> *Paired code-review experiment (`make review`, Experiment 4) caught `2 / 2` implementation bugs (`C1` rounding overpayment, `C2` missing auth) with `0` false blocks on `N1/N2` — **`5 / 5` planted hard bugs caught end-to-end**.*

### Three Counter-Intuitive Takeaways
1. **Repo roaming is the #1 quota killer**: Just 2 shell calls by a reviewer agent bloated input tokens by **3.2x (`16.4k -> 52.2k`)**; 8–10 exploratory calls in a monorepo routinely cross `200k` tokens. Inlining key code facts into a `<=120`-line digest with an explicit *"Do not run commands"* rule saves **69.7%** of tokens with zero loss in bug detection.
2. **Never run design reviews in `-C /tmp/empty`**: Moving the reviewer out of the repository saved only **289 tokens (<2%)** because the `9,344`-token system/constitution prefix already hits **100% Prompt Cache**, *and* stripping the project root `AGENTS.md` caused the reviewer to miss project-specific lock-ordering invariants (downgrading a real deadlock from **Blocker** to **Suggestion**).
3. **Never penalize writing tests**: Early versions counted test files toward the `>3 files` high-risk threshold—creating a perverse incentive to skip unit tests. `risk.sh` automatically excludes docs, `tests/`, `*.test.*`, `*.spec.*`, and 10 package-manager lockfiles unless `.workflow/risk-paths.txt` matches.

---

## Quick Start (60 Seconds)

Works with **any language stack** (TypeScript, Python, Go, Rust, Java, etc.)—requires only `bash`, `git`, and `make`.

### A. Adopt Git & Review Gates in Any Repository

```bash
git clone https://github.com/yongf-dev/dotagents.git ~/dotagents

# First-time setup in a project (creates thin .workflow/ config + .githooks/pre-push)
~/dotagents/scripts/init-workflow.sh /path/to/your-repo

# Later: upgrade shared gate scripts across all your repos without touching repo configs
~/dotagents/scripts/init-workflow.sh /path/to/your-repo --sync
```

Inside `/path/to/your-repo`:

```bash
make risk                                              # none | low | high
scripts/workflow/design-review.sh docs/plan-digest.md  # <=120L / <=6KB architecture gate
make review                                            # Tiered Codex -> Claude failover review
```

### B. Enable the Unified 3-CLI Control Plane & Skill Bus (Machine-Wide)

```bash
cd ~/dotagents
./install.sh --dry-run      # Preview symlinks & backups (never touches settings.json or API keys)
./install.sh --with-hooks   # Link rules, skills/*, ~/.ai-memory, and non-shadowing global git hooks
```

Optional: install SHA-256 pinned third-party skill suites (`superpowers`, `grill-me`, `ponytail` with cross-CLI compatibility patch) or cold-archive low-frequency skills:

```bash
./codex/install-locked-skills.sh              # Install to Codex + broadcast leaf symlinks to Antigravity & Claude
python3 scripts/skill-archive.py --cli all    # Dry-run preview across all 3 CLIs
python3 scripts/skill-archive.py --cli all --apply  # Move non-core skills to skills-archive/
```

---

## Deep Dive: What Ships in the Box

### Pillar 1 · Unified Rules & Skill Bus
- **Drift-Proof Shared Core (`core.md` + `scripts/sync-core.sh`)**: Maintain role-specific constitutions (`agy/AGENTS.md`, `CLAUDE.md`, `codex/AGENTS.md`) while keeping shared verification, Git authorization, and memory rules in `core.md`. `.githooks/pre-commit` blocks commits if any file drifts.
- **Write-Once Skill Broadcast (`skills/*`)**: Drop any skill folder containing `SKILL.md` into `skills/` and run `./install.sh` to symlink it across `~/.gemini/config/skills/`, `~/.claude/skills/`, and `~/.codex/skills/` with automatic timestamped backups.
- **Deterministic `skills.lock` + Patching**: Pins GitHub release tarballs by SHA-256 hash and applies `codex/patches/ponytail-codex.patch` so Claude-first plugins run cleanly in Codex and Antigravity.
- **Physical Skill Cold-Archiver (`scripts/skill-archive.py`)**: Moves rarely used or overlapping sub-skills out of active discovery so they consume **0 always-on tokens**.
- **Opt-In Permission Allowlist & Token-Saving Hook Examples**: See [`examples/permissions-allowlist.json`](./examples/permissions-allowlist.json) for safe read-only/test pre-authorizations and [`hooks/optional/codegraph-prompt-filter.sh`](./hooks/optional/codegraph-prompt-filter.sh) for waking CodeGraph *only* on code-related prompts.

### Pillar 2 · Quota-Aware Fail-Closed Gates
- **`risk.sh`**: Classifies changes into `none` (docs only), `low` (`<=3` production source files, 0 high-risk paths), or `high`.
- **`design-review.sh` & `review.sh`**:
  - Enforces size caps (`<=120` lines / `6KB` for design/audit digests; `<=2000` diff lines for code).
  - Supports `--mode audit` on `design-review.sh` to vet full-module QA, release-acceptance, or full-site UI audit plans for blind spots before executing large runs (with isolated `audit-plan` state & usage logs).
  - Auto-escalates round 1 to `effort=medium` **only** when `.workflow/risk-paths.txt` matches; keeps `>3` normal files and round 2+ incremental diffs at `effort=low`.
  - Blocks 0-diff re-runs (`exit 1`), prevents race conditions via atomic directory locks (`.review/.lock-*`), caps retries (`2` design / `3` code rounds, `exit 6`), and logs every call to `.review/usage.log`.
- **`pre-push.sh` & Baseline-Extracted `pr-checklist.yml`**:
  - Unified `DEFAULT_BRANCH` resolution (`workflow.defaultBranch` -> `origin/HEAD` -> `main` / `master`) across `lib.sh`, `risk.sh`, `review.sh`, and `task-*.sh`.
  - `pre-push.sh` unsets caller `DEFAULT_BRANCH` env vars, cross-checks local config against `git ls-remote --symref` (**fail-closed** on mismatch or ambiguity), blocks direct high-risk pushes, verifies `.review/<sha>.md` SHA + strict executor allowlist + verdict, and runs `make verify`.
  - `pr-checklist.yml` extracts `risk.sh`, `check-pr-body.sh`, and `.workflow/*` **from `$BASE_REF`** (`git show "$BASE_REF:..."`) into a temp sandbox so an agent cannot weaken gate scripts inside its own PR.
  - **Threat Model & GitHub Pairing**: `dotagents` is an *AI Agent Engineering Harness* (preventing autonomous agent drift, skipped reviews, silent `exit 0` rate-limit passes, and in-PR script tampering)—not a cryptographic control against a malicious human with push rights (`--no-verify` or hand-crafted local `.review/<sha>.md`). `.review/<sha>.md` stays gitignored by design to avoid commit-SHA chicken-and-egg loops. Because GitHub's `pull_request` event executes workflow YAML from the PR merge ref (an in-YAML self-diff `exit 1` could be deleted by a tampered PR while blocking legitimate `--sync` upgrades), copy [`examples/CODEOWNERS`](./examples/CODEOWNERS) to `.github/CODEOWNERS` and enable `"Require review from Code Owners"` + Required Status Checks in GitHub Branch Protection / Rulesets so changes to `/.github/workflows/` require human maintainer sign-off.
- **Guarded Dependabot Config & Metadata-Only Auto-Merge (`gen-dependabot.sh` + [`examples/github-workflows/dependabot-auto-merge.yml`](./examples/github-workflows/dependabot-auto-merge.yml))**: `init-workflow.sh` auto-discovers single/monorepo `npm`, `pip`/`uv`, and `github-actions` ecosystems to generate `.github/dependabot.yml`; pair with the opt-in `dependabot-auto-merge.yml` workflow (`pull_request_target` with **zero untrusted PR code checkout**, consuming `dependabot/fetch-metadata@v3` only, blocking `github-actions` / `semver-major` / core framework & DB driver packages, requiring green CI checks, and binding both approval and squash auto-merge to `--match-head-commit "$HEAD_SHA"`).

### Pillar 3 · Parallel Worktrees, Metrics & Built-in Skills
- **Isolated Multi-Agent Worktrees (`task-start.sh` / `task-list.sh` / `task-finish.sh`)**:
  - `task-start.sh <name> [type]` creates sibling worktrees (`../<repo>-wt/<type>-<name>`) with overwrite protection.
  - `task-finish.sh <branch>` enforces **7 preconditions** before cleanup (PR is `MERGED`, target branch matches default branch, worktree clean, local & remote SHAs match `pr_head`, zero open dependent PRs, main checkout clean & fast-forwardable) and deletes remote refs atomically via `--force-with-lease`.
- **D10 Engineering Metrics Ledger (`record-metrics.sh`)**: Appends `merged_at,branch,pr_number,risk,review_executor,review_rounds,ci_first_pass,rework_commits,post_merge_defects` to `.workflow/metrics.csv` using `fcntl.flock` deduplication (inspects first-commit check-runs for true `ci_first_pass` and supports `--defects <n>` post-merge backfill).
- **5 Production Built-in Skills**:
  - **`skills/layered-arch-review`**: Top-down **six-layer architecture & codebase rot review** (`L1` domain boundaries -> `L6` engineering hygiene). Locks design invariants before reading source code, auto-advances layers while pausing only on real business decisions, supports conditional backtracking, enforces an anti-over-refactoring guardrail + dead-code proof, and requires a standalone full-report turn before asking next steps.
  - **`skills/financial-control-audit`**: Internal **financial & fund-control red-team audit** for POS, PMS, billing, and ERP systems. Covers 7 universal fund-leak attack surfaces (shortcut bypasses, split-order thresholds, cash-drawer/shift fraud, non-cash equity leaks, reversals/write-offs, blacklist overrides, UI/API loop gaps) + 6 cross-cutting checks (self-approval, token replay, cross-tenant IDOR, concurrency races, duplicate refunds, ledger invariants), with a standalone graded report turn and TDD remediation loop.
  - **`skills/workspace-security-audit`**: **Zero-dependency** defensive white-box security scanner (`scripts/audit-scan.mjs`, Node 18+ built-ins only, 12 unit tests) + online threat-intel pre-flight workflow. Features **Fail-Closed exit codes (`0/1/2/3`)**, public-registry allowlisting for OSV queries (preventing private package-name leakage), auto-discovery for single/multi-repo workspaces, and deterministic static checks (including AES-GCM `authTagLength`, JWT algorithm pinning, Docker/Nginx/SQL/SSRF heuristics).
  - **`skills/ui-layout-audit`**: **Zero-dependency** multi-viewport real-browser layout auditor (uses Node 22+ native `fetch`/`WebSocket` against local Chrome/Chromium CDP on macOS & Linux—no Playwright/Puppeteer install). Checks **7 layout invariants** across `1440x900`, `1024x768`, `768x1024`, and `390x844`: single-line control wrapping, Canvas-measured input placeholder/value clipping, ancestor overflow clipping, pairwise bounding-box occlusion, off-screen modal footers, **table column-width skew (`col_width_skew`)**, and mobile touch target sizing.
  - **`skills/dispatch-templates`**: Structured 5-element briefs (`/feature`, `/bugfix`, `/high-risk-change`) that lock subagents to an explicit writable-file allowlist and `<=15`-line evidence summary.

### Pillar 4 · Dual-Layer Cross-CLI Shared Memory
- **High Signal, Near-Zero Token Overhead**: Replaces noisy full-transcript scrapers with `~/.ai-memory/MEMORY.md` (cross-project `[PREF]` & `[BUG]`, `<100` lines) + per-repo `./.ai-memory.md` (top 10-line `[HANDOFF]` block + `[DECISION]` & multi-round `[BUG]` records).
- **Non-Shadowing Global Git Hooks (`hooks/_forward_local` + `hooks/post-commit`)**: Forwards all 13 standard Git hooks (`pre-commit`, `pre-push`, `commit-msg`, etc.) to each repository's local `$GIT_COMMON_DIR/hooks/*` while printing a single-line `[AI-MEMORY CHECK]` nudge if `.ai-memory.md` hasn't been touched in 20 minutes.

---

## Bilingual Gate Output (`GATES_LANG`)

All core gate scripts and hooks default to **English** (`GATES_LANG=en`) and natively support **Chinese** (`export GATES_LANG=zh`). Both English (`VERDICT: PASS|BLOCK`, `Executor:`) and Chinese (`结论：通过|阻塞`, `审核执行方：`) review records and PR checkboxes are accepted interchangeably.

<details>
<summary><strong>Configuration Files & Environment Variables Reference (Click to expand)</strong></summary>

### Per-Repository `.workflow/` Configuration
- **`.workflow/risk-paths.txt`** (one ERE per line):
  ```text
  ^src/(auth|billing|migrations)/
  ^deploy/
  ^\.github/
  ^scripts/workflow/
  ```
- **`.workflow/review-rules.txt`**: One-paragraph domain invariants injected into `review.sh` and `design-review.sh` prompts.
- **`.workflow/pr-checks.conf`** (4 TAB-separated columns: `path_regex<TAB>checkbox_label<TAB>skip_tag_prefix<TAB>hint`):
  ```text
  ^web/	Browser smoke test passed	Browser test skipped	Touched web/ UI
  ```

### Environment Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `GATES_LANG` | `en` | Output & review prompt language (`en` or `zh`) |
| `CLAUDE_REVIEW_MODEL` | `sonnet` | Model alias locked during `claude -p` failover (prevents accidental Opus burn) |
| `REVIEW_EFFORT` | `medium` (high-risk path) / `low` (other) | Override round-1 reasoning effort in `review.sh` |
| `REVIEW_EFFORT_INCR` | `low` | Override round-2+ incremental diff effort in `review.sh` |
| `DESIGN_EFFORT` / `DESIGN_EFFORT_INCR` | `low` / `low` | Reasoning effort for round 1 / round 2 in `design-review.sh` |
| `MAX_DESIGN_LINES` / `MAX_DESIGN_BYTES` | `120` / `6144` | Hard size cap for architecture digests (`ALLOW_LARGE_DESIGN=1` to override) |
| `MAX_DIFF_LINES` | `2000` | Hard diff line cap for code review (`ALLOW_LARGE_DIFF=1` to override) |
| `MAX_DESIGN_ROUNDS` / `MAX_REVIEW_ROUNDS` | `2` / `3` | Hard retry fuse per plan/branch (`FORCE_REVIEW_LIMIT=1` for human override) |

</details>

---

## Tested Like Production

Zero external test frameworks required. Five self-contained test suites (200+ assertions) plus the [`tests/collab-bench/`](./tests/collab-bench/README.md) benchmark harness mock rate-limit failovers, `exit 0` malformed responses, forged SHA/executor review files, `DEFAULT_BRANCH` spoofing, `main` vs `master` auto-detection, `init-workflow.sh` dirty-sync backups & custom `core.hooksPath` / `.githooks` chaining, `$BASE_REF` anti-tamper extraction, Dependabot metadata-only auto-merge guardrails, `task-finish.sh` 7-precondition cleanup, dual-process mutex contention, and `flock` CSV escaping:

```bash
bash tests/test_workflow_gates.sh            # risk, design-review, review, pre-push, init-workflow, BASE_REF, en/zh
bash tests/test_post_commit_hook.sh          # _forward_local 13 hooks, worktrees, recursion guards
bash tests/test_task_worktree.sh             # task-start, task-list & task-finish 7 preconditions on main/master
bash tests/test_record_metrics.sh            # first-commit CI, --defects backfill, flock dedup, RFC-4180 CSV escaping
bash tests/test_gen_dependabot.sh            # monorepo dependabot.yml discovery & metadata-only auto-merge guardrails
bash tests/collab-bench/run_exp3_fallback.sh # 0-quota failover drill (3/3 vs. 67% naive pipe false-pass rate)
```

## License

[MIT](./LICENSE)
