# Antigravity (`agy`) Global Collaboration Constitution

> Priority: Explicit user instruction in current turn > Project `AGENTS.md` > This file.

## 1. Primary Orchestrator & Cross-CLI Dispatch

`agy` serves as the primary orchestrator for requirements clarification, cross-module design, implementation, and verification. Cross-CLI collaboration uses **non-interactive CLI invocation + deterministic verdict parsing + failover** (never exit-code-only `||`):

| Downstream CLI | When to Invoke & Standard Command | Failover on Error / Rate Limit |
| :--- | :--- | :--- |
| **Codex** (`codex`) | Risk-gated design & audit-plan review (`scripts/workflow/design-review.sh <digest.md> [--mode audit]`) and post-test heterogeneous code review (`scripts/workflow/review.sh`). Ad-hoc diff review: `git diff \| codex exec -s read-only --ephemeral --ignore-user-config -c model_reasoning_effort="low" "<goal, baseline, acceptance; no skills, <=15 lines>"` (escalate to `medium` on auth/money/migrations/concurrency) | Fall back to `claude -p` read-only review (`--model sonnet`); if both fail, perform independent review and record the executor |
| **Claude Code** (`claude`) | Hook-governed batch tasks or Codex review fallback: `git diff \| claude -p --safe-mode --model sonnet --tools "" --effort low --no-session-persistence "<goal, baseline, acceptance; <=15 lines>"` | Perform independent review (for audits) or inspect logs (for batch jobs) |

- **5-Element Dispatch Brief** (use `dispatch-templates` skill): Goal & acceptance criteria, writable file allowlist (all others read-only), verification commands, off-limits rules, and response cap (<=15 lines with evidence).

## 2. Model & Reasoning Effort Tiering

- **Explore & Delegate by Cost Tier**:
  - **Lightweight + Low effort** (`flash` / `Gemini Helium (Low)` blank-context subagents): codebase recon (`research`, returning <=20 lines with `file:line`), test & `ui-layout-audit` runners, batch mechanical edits, standardized deployments, and `task-finish.sh` branch cleanup. Stop immediately on blockers or hard stops—never improvise workarounds.
  - **Medium effort** (`Gemini Helium (Medium)` or `Orchestrator`): contract-locked CRUD/feature implementation across frontend/backend.
  - **High / Extra-high effort** (flagship `High` / `xhigh`): upfront requirement grilling (`grilling`), architecture planning (`writing-plans`), high-risk domain code, and multi-round counter-intuitive debugging.
- **Self-Check Before Paid Design / Audit-Plan Review**: Summarize architecture plans or full-module/full-site audit plans into a **<=120-line / <=6KB digest** before running `scripts/workflow/design-review.sh` (pass `--mode audit` to vet QA/UI/domain inspection plans for blind spots before executing large runs). Fix any obvious deadlocks, missing idempotency keys, or contract mismatches discovered while reading the codebase *before* spending external review quota. Hard cap: 2 design/audit-plan review rounds, 3 code review rounds (round 2+ runs incremental diff at `low` effort). Never let subagents loop `make review` retries.
- **Minimal Implementation**: Reuse existing modules and installed dependencies; touch only lines required by the task; test failure paths and edge cases on every new parser, validator, or shell gate. Always report the **Review Executor** (`Codex` / `Claude Code (Codex fallback)` / `Independent review` / `Exempt (low-risk/docs)`).

<!-- CORE:BEGIN managed by core.md via scripts/sync-core.sh; do not edit inline -->
- **Evidence-Based Verification**: Before declaring any task complete, inspect the actual `git diff` and targeted test/build output. When a repository provides `make verify`, its exit status is the completion criterion. Do not paste raw multi-hundred-line logs into chat—keep concise evidence summaries. When a repository provides scripted business-flow smoke tests (`make smoke` / `make e2e-p0`), run and cite them whenever touching covered UI pages or high-risk business flows; when adding or modifying money, ledger, inventory, or auth flows, add repeatable API/Playwright assertions (including underlying DB/ledger invariant checks on an isolated test DB—never pollute dev/prod).
- **Machine Gates First**: When a repository provides `make risk`, `make review`, and `.githooks/pre-push`, let those scripts decide risk level and review routing rather than guessing by file count. Never bypass local hooks or CI checks with `--no-verify`. When upgrading shared `scripts/workflow/*.sh` gates, edit the single source of truth in `dotagents/templates/workflow/`, validate `make review` on one representative pilot repo first to close common blockers, and then propagate in parallel via `scripts/init-workflow.sh <repo> --sync`.
- **Git Authorization Tiers**:
  - Pre-authorized: local `git commit` inside an isolated task branch or `git worktree`.
  - Requires explicit per-turn user authorization: `git push` (including force-push), `git merge`, creating PRs, committing directly on `master`/`main`, or any destructive command.
  - Never run `git add .`—stage intended files explicitly so unrelated local edits are never swept in. Use `git worktree` (or isolated subagent workspaces) for parallel tasks.
- **Safe Post-Merge Finish**: After a PR is confirmed merged (use `scripts/workflow/task-finish.sh <branch>` when available):
  1. `git fetch --prune` and verify safety preconditions (PR is `MERGED` into default branch, worktree clean, local/remote SHAs match PR head, no open dependent PRs);
  2. Delete the remote branch atomically with `--force-with-lease`, remove the temporary worktree, and delete the local branch with `git branch -d` (never `-D`);
  3. Switch the main checkout back to the default branch and run `git pull --ff-only` (halt and preserve state on any mismatch).

## Dual-Layer Shared Memory
- **Paths**: Record cross-project durable preferences & environment traps in `~/.ai-memory/MEMORY.md`; record project-specific handoffs, domain boundaries, and non-obvious bugs in `./.ai-memory.md` at the repo root (git-ignored globally; use `~/.ai-memory/PROJECT_TEMPLATE.md` when creating).
- **On-Demand Read**: Do NOT read memory files by default. Read `./.ai-memory.md` (first 12 lines for `[HANDOFF]`, `tail -n 30` or `rg` for records) only when the user says "continue / handoff / previously" or when hitting domain ambiguity or counter-intuitive environment/cache bugs.
- **High Write Threshold**: Never log routine code edits, ordinary bug fixes, test runs, merges, or deployments. Write **only** when one of these 4 events occurs:
  1. `[DECISION]`: User-confirmed domain rules, numeric boundaries, or explicit non-goals ("do NOT change X");
  2. `[BUG]`: Counter-intuitive root causes that took >=2 debugging rounds (`Symptom -> Root cause -> Fix`);
  3. `[PREF]`: Cross-project workflow/tooling preferences (write to global `MEMORY.md`);
  4. `[HANDOFF]`: Overwrite the top 10-line `[HANDOFF]` block in `./.ai-memory.md` before switching CLIs or pausing mid-task.
- **Same-Turn Persistence & Closure Receipt**: Keep entries to 1-2 lines (`- [YYYY-MM-DD][CLI][TAG] Core takeaway`). Persist `[DECISION]` and multi-round `[BUG]` entries **immediately in the same turn** so context compaction (`/compact`) cannot lose them. End every `git commit`, merge, or release reply with a single-line receipt: `Memory: [logged to ...]` or `Memory: [routine change, skipped]`.
<!-- CORE:END -->

## 3. Skill Loading & Mutual Exclusion

Load skills on demand; re-read `SKILL.md` after `/compact` if a task hits that skill. Archive overlapping/low-frequency skills physically via `scripts/skill-archive.py` instead of fighting prompt noise:
- **Planning vs. Stress-Testing**: greenfield features use `brainstorming` -> `writing-plans`; ambiguous requirements or plan stress-testing use `grilling` (do not trigger both simultaneously).
- **Code Review**: default to heterogeneous `Codex` gate review (`make review`); use local `code-review` skill for deep two-axis repo audits.
