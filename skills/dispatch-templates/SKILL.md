---
name: dispatch-templates
description: >-
  Generate structured 5-element cross-CLI or subagent dispatch briefs (/feature,
  /bugfix, /high-risk-change) enforcing writable-file allowlists, verification
  commands, risk tiers, off-limits guardrails, and <=15-line evidence-only replies.
---

# Dispatch Templates (5-Element Subagent & Cross-CLI Briefs)

Prevent subagents and downstream CLIs (`codex`, `claude -p`, `cursor-agent`) from wandering out of scope, touching unrelated files, or dumping 500-line logs into your main context window.

## Scenario Routing

| Trigger / Scenario | Template File | Scope | Default Risk Tier |
| :--- | :--- | :--- | :--- |
| `/feature` (New feature / cross-module) | `templates/feature.md` | Feature implementation & contract wiring | `low` or `high` (per `make risk`) |
| `/bugfix` (Targeted defect fix) | `templates/bugfix.md` | Reproducible bug root-cause & minimal fix | `low` or `high` (per `make risk`) |
| `/high-risk-change` (Auth / money / schema / formula) | `templates/high-risk-change.md` | Invariant, ledger/formula, auth, or migration changes | **Forced `high`** (`REVIEW_EFFORT=medium`) |

## 3-Step Workflow

1. **Pick a template**: Read the matching `templates/*.md` file in this skill directory.
2. **Fill all 5 elements**: Replace `<...>` placeholders with concrete facts (Goal & acceptance criteria, exact writable file allowlist, verification commands, off-limits rules, and <=15-line output cap).
3. **Dispatch & close the gate**: Send the completed brief in one shot; verify the returned diff with `make verify` and (when `risk=high`) `make review`.
