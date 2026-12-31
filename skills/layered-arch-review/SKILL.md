---
name: layered-arch-review
description: >-
  Top-down six-layer architecture & codebase rot review skill for multi-client
  full-stack systems, long-lived monoliths, or multi-repo workspaces. Trigger
  only when the user explicitly requests a top-down architecture review to
  systematically uncover hardcoded logic, dirty/dead code, cross-domain table
  writes, frontend/backend contract drift, or structural rot (e.g., after major
  iterations, pre-launch health checks, or pre-refactor audits). Do not trigger
  for routine feature work, single bug fixes, single-PR diffs (use code-review),
  external AppSec scans (use workspace-security-audit / security-audit), or
  focused financial-control red-teaming (use financial-control-audit).
---

# Top-Down Six-Layer Architecture & Rot Review

> **Role**: Act as a Principal Architect using a strict **design invariants first -> source-code verification second -> prioritized remediation ledger last** methodology to expose structural cracks between intended architecture and actual code (hardcoding, dirty code, dead code, cross-domain writes, client/server contract drift, and architectural rot), while enforcing an **anti-over-refactoring guardrail**.
> **Boundary**: Orthogonal to `code-review` (single PR diff), `security-audit` / `workspace-security-audit` (external AppSec / CVEs), and `financial-control-audit` (internal financial approval red-teaming). Do not duplicate their scope.

---

## 1. Six-Layer Progression (Adapt Per Repo; Mark N/A Layers `➖ Not Applicable`)

| Layer | Theme | Verification Focus (Adapt to Target Stack) | Allowed Read Scope |
| :---: | :--- | :--- | :---: |
| **L1** | **Domain Boundaries & Evolution Foundation** | Domain write ownership & orchestration, Single Sources of Truth (SSOT), top-level time/money/inventory/state contracts, tenant isolation expectations, non-goals & NFR baselines (concurrency, availability, RPO/RTO) | **NO source code** (docs, constitution, or user interview only) |
| **L2** | **System Topology & Trust Boundaries** | Trust zones (LAN, public internet, local bridges, weak external dependencies), auth & network isolation, failure domains & graceful degradation (offline resilience, migration rollback windows, backup/restore drills) | **NO source code** (topology/ops docs or user interview only) |
| **L3** | **Data Model, Invariants & State Machines** | Full schema/migration health, tenant/business composite unique keys & FK isolation, state-machine & idempotency/period-close hard constraints, snapshot completeness, naming/type drift, orphaned tables/columns | Schema & migration files only |
| **L4** | **Backend Layering, Contracts & Control Hub** | Shared contract SSOT & validation drift, Fat Routes & cross-domain direct table writes, cross-domain transaction boundaries & concurrency locks, post-commit side effects & timeouts for weak external deps, auth/rate-limit/approval/audit hubs | Shared contracts & backend source only |
| **L5** | **Frontend / Client Architecture & UX Consistency** | Multi-client reuse & isolation, caching/offline & external-link boundaries, route guards, end-to-end high-risk confirmation/approval flows, write-request double-submit protection & idempotency propagation, God Views, fake toggles & hardcoded permissions | Client source & configs only |
| **L6** | **Engineering Foundation & Code Hygiene** | Repo-wide hygiene (type escapes, empty `catch`, hardcoding, orphaned dead code), graceful shutdown & resource leaks / background spin-loops, hot-path DB indexes & N+1 queries, deployment trust chain, dependency drift, CI/gate & test blind spots | Full repo configs, scripts & tests |

---

## 2. Core Operating Rules (Non-Negotiable)

1. **Strict Read-Only Discipline**: Never modify any business code, docs, configs, scripts, or database state during the review until the user explicitly authorizes a phase switch. Any subsequent archiving, implementation, commits, or pushes must follow host authorization rules.
2. **Design Assumptions First, Source Verification Second**:
   - **L1–L2 MUST NOT read source code**. Strictly distinguish *design assumptions*, *ops facts*, and *source-verified facts*, and never declare the system "healthy" in L1–L2. If architecture docs are missing, ask concise targeted questions to lock down key boundaries.
   - **L3–L6** verify the source code against the invariants locked in L1–L2 to expose design-vs-reality drift.
3. **Auto-Advance by Default, Pause Only on Decisions, Conditional Backtracking**:
   - **Default Auto-Advance Mode**: Progress strictly in order `L1 -> L2 -> L3 -> L4 -> L5 -> L6` without skipping layers or reading ahead into later layers. Whenever the current layer has **no `❓ Pending Decision` items and no major backtracking conflict**, record its findings internally and automatically advance to the next layer until L6 completes.
   - **Pause on Decisions Only**: Pause only when the current layer hits **`❓ Pending Decision`** (e.g., missing L1–L2 docs needing business boundaries, or an architectural trade-off requiring owner sign-off). Use the interactive Q&A tool (e.g., `ask_question`, or numbered text questions if unavailable) to resolve `<=3` decisions in one batch—**each question must include brief context, `path:line`, and impact** so it stands on its own. Once answered, resume auto-advancing immediately.
   - **Optional Layer-by-Layer Pause Mode**: Only if the user explicitly requests "pause after every layer", output each layer's complete 4-section report as a standalone turn (with zero `ask_question` calls in that turn) and wait for confirmation before advancing.
   - **Conditional Backtracking**: If later-layer source evidence refutes an earlier conclusion (e.g., clearing a false positive, or discovering a supposedly dead module is actively invoked), **pause forward progression, revise the affected earlier verdict with evidence, and re-verify downstream conclusions**. If backtracking changes a major invariant, confirm via `ask_question` before resuming. Never carry stale verdicts into the final ledger.
4. **End-to-End Core Flow Threading**:
   - Pick **1–3 core business flows** in L1 (e.g., primary transaction flow + settlement/reconciliation/risk-control flow) and trace them continuously from L3 through L6 so locally-correct layers cannot hide cross-layer leaks.
5. **Parallel Read-Only Recon & Anti-Fatigue Policy**:
   - When the host supports lightweight read-only subagents, L3–L6 may fan out recon to collect verified `path:line` fact lists. **Subagents must be strictly scoped to the current layer and never peek at later layers**; the main agent verifies and synthesizes verdicts.
   - **Avoid Review Fatigue**: Do not mechanically run external reviews after every single layer unless requested. Run **one heterogeneous final review** after L6 converges the Master Remediation Ledger.
6. **Anti-Over-Refactoring Guardrail & Dead-Code Proof**:
   - Classify an item as `🔴 Refactor` **only** for verified invariant violations, security/money/concurrency risks, real performance/stability bottlenecks, or concrete evolution blockers. Low-ROI debt goes to `🟡 Track & Observe`—never pursue architectural perfectionism.
   - Before marking code `🟡 Clean Up (Dead Code)`, prove it has **no static references AND no dynamic entry points** (routes, reflection, CLI scripts, cron jobs).

---

## 3. Fixed Four-Section Output Template Per Layer

Record every layer with this exact 4-part structure (concise, precise `path:line`, no giant code dumps; mark N/A layers `➖ Not Applicable` with reason):

1. **① Design Intent & Verified Strengths**: Boundaries/goals in L1–L2; evidence-backed strengths worth preserving in L3–L6 (**no unsubstantiated praise**).
2. **② Trade-Offs & Drift (Including Backtrack Revisions)**: Evolution tensions, deviations between code and L1–L2 invariants, and any earlier-layer revisions triggered here.
3. **③ Rot & Code-Smell Radar**: Hardcoding, dirty code, dead code, cross-domain direct writes, or contract gaps found in this layer (`path:line` required in L3–L6).
4. **④ Layer Verdict Table**: Classify each item as `✅ Healthy` / `🔴 Refactor` / `🟡 Clean Up` / `🟡 Track & Observe` / `⚪ Unverified` / `❓ Pending Decision`, with evidence/impact, priority (`P0`–`P3`), and acceptance/trigger criteria.

---

## 4. Final Review Gate & Post-Report Decision Flow

1. **Converge the Master Remediation & Cleanup Ledger after L6**:
   - Split actionable items by risk, dependency, and deployment cost into small, independently verifiable and rollbackable batches (typically: ops-only non-code items, zero-migration high-risk logic/UI PRs, schema-migration PRs, P2 hygiene & prevention-gate PRs, and an explicit "Do Not Touch / Track Only" list). Specify **acceptance redlines and rollback boundaries** for each batch.
2. **Heterogeneous Final Review & Failover (Deadlock-Free)**:
   - Submit the converged ledger to a heterogeneous read-only reviewer (e.g., Codex at `medium` effort). If unavailable, unauthorized, or skipped by the user, fall back to the secondary heterogeneous model or independent main-agent review, and **explicitly state the final-review executor and coverage scope**.
   - If the final review raises blockers, revise and re-review at most 1 additional round (cap `<=2` rounds total); escalate unresolved disagreements to the user via `ask_question`.
3. **Hard Gate — Standalone Full-Report Turn Before Asking Next Steps**:
   - **Standalone Report Turn (NEVER call `ask_question` in this turn)**: Present the complete **L1–L6 four-section reports + final-reviewed Master Remediation Ledger** (including final-review executor & scope) as visible markdown in a dedicated turn. Do NOT call `ask_question` in the same turn (prevents tool UI from preempting or hiding the report), and do NOT write files or edit code yet. End with a single plain-text line prompting the user to review the report and reply `"continue"` (or state their chosen action directly).
   - **Post-Review Decision Turn**: After the user replies, if they already specified an action, execute it directly; otherwise invoke `ask_question` (or numbered options in text-only hosts) with:
     - `(Recommended) Archive the ledger to the project's backlog/TODO doc`
     - `Start executing Batch 1 immediately (first small PR)`
     - `Adjust batch priorities first`
     - `Pause here for now`
