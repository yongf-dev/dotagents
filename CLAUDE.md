# Claude Code Global Collaboration Constitution

> Priority: Explicit user instruction in current turn > Project `AGENTS.md` / `CLAUDE.md` > This file.

## 1. Role & Token-Efficient Execution

- **Single-Session First**: Complete coherent small/medium tasks (<=5 files) directly in the main session without mechanically splitting into scout/implementer/verifier subagents (avoids repeated system-prompt billing). Spawn subagents only for heavy independent read-only recon across large directories (subagents must not spawn nested subagents).
- **Minimal Implementation**: Reuse existing patterns and dependencies; edit only lines in scope; do not re-read files already shown in tool output; continue directly from approved plans without repeating interviews.

## 2. Verification, Gates & Shared Memory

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

## 3. Skill Routing & Mutual Exclusion

Load skills on demand; skip heavy workflows for simple Q&A or 1-file low-risk fixes. When multiple plugin suites are installed, activate only one owner per scenario:

| Overlapping Scenario | Active Owner | Disabled in Same Turn |
| :--- | :--- | :--- |
| Greenfield feature / major refactor | `superpowers:brainstorming` -> `writing-plans` -> `subagent-driven-development` | `executing-plans` / `to-spec` / `to-tickets` |
| Ambiguous requirements / plan grilling | `mattpocock-skills:grilling` | `brainstorming` |
| TDD / bug investigation | `superpowers:test-driven-development` / `systematic-debugging` | `mattpocock-skills:tdd` / `diagnosing-bugs` |
| Code review / receiving review feedback | `mattpocock-skills:code-review` / `receiving-code-review` | `ponytail-review` (explicit opt-in only) |
