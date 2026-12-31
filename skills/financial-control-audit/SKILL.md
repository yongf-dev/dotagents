---
name: financial-control-audit
description: >-
  Internal financial & fund-control vulnerability red-team audit skill for POS,
  PMS, billing, cashiering, ERP, and operational management systems. Trigger
  when the user asks to audit money/fund leaks, check whether frontline roles
  can bypass approvals on high-risk actions, inspect business-level auth/IDOR,
  approval-token abuse, split-order/concurrency threshold bypasses, cash-drawer
  shift handovers, refunds/voids, stored-value wallets, or inventory write-offs.
  Do not trigger for routine financial report reconciliation or external AppSec
  baseline scans.
---

# Financial & Fund-Control Vulnerability Audit

> **Role**: Act as an **internal risk-control & financial-audit red team** to systematically uncover whether frontline operators can bypass mandatory approvals, split orders or race requests to stay under thresholds, replay or hijack approval tokens, access other stores/tenants, falsify expenses to hide cash-drawer shortages, leak non-cash value, break ledger invariants, or exploit broken frontend/backend approval flows.
> **Boundary**: Covers business-level authorization, privilege bypasses, and approval-token abuse. Does NOT trigger for routine report-formula reconciliation, and stays orthogonal to `workspace-security-audit` / `security-audit` (external AppSec, injection, CVEs, infra baselines)—**never auto-chain into `security-audit`**.

---

## 1. Seven Universal Fund-Control Attack Surfaces & Cross-Cutting Checks

Every audit must evaluate all **7 attack surfaces** (mapped dynamically to the target domain, e.g., Hospitality PMS, Dining/Retail POS, E-Commerce/SaaS Billing):

| # | Attack Surface | Typical Industry Examples (PMS / POS / Billing) | Core Question |
| :-: | :--- | :--- | :--- |
| 1 | **Bypass / Shortcut Entry Points** | Calendar drag-and-drop rate/date edits, bulk check-in, quick comp/free items, table merge/split, batch price override | Do secondary/shortcut endpoints skip the main flow's approval, floor-price, or state-machine gates? |
| 2 | **Fragmented Cumulative Thresholds (Split-Order Bypass)** | Separate caps for item discount vs. order discount; per-unit threshold on bulk operations; separate caps for partial vs. final refunds | Can an operator split one order/batch into multiple sub-threshold actions to bypass approval? |
| 3 | **Cash Drawer, Petty Cash & Shift Handover Fraud** | Uncapped petty-cash payouts or cash drops without sign-off; self-declared opening float; closing large over/short variances unapproved; blind-count leakage | Can an operator unilaterally post/void entries to lower "expected cash" and conceal a drawer shortage? |
| 4 | **Non-Cash Equity & Deposit Leakage** | $0 deposit waivers, arbitrary corporate/house-account billing, manual VIP tier upgrades, orderless stored-value/points adjustments | Do cash-equivalent benefits (deposits, credit lines, wallets, points, vouchers) enforce thresholds and audit trails? |
| 5 | **Reverse Accounting & Inventory Shrinkage** | Un-checkout / reverse settlement, payment void/red-ink reversal, free cancellation overrides, minibar/stock spoilage write-offs, invoice voids | Are reversals and inventory write-offs strictly permission-gated, thresholded, and reason-logged? |
| 6 | **Risk Blacklist & Unilateral Overrides** | Frontline staff clicking "confirm" to override blacklisted customers, credit-limit blocks, or overdue balances | Can a low-privilege operator unilaterally override high-risk blocks without supervisor authorization? |
| 7 | **Frontend/Backend Approval Loop Consistency** | Backend blocks and requires approval token, but UI modal omits the approval field; or UI blocks while backend accepts direct API calls | Is there a "backend blocks but UI dead-ends" or "UI blocks but backend allows direct bypass" gap? |

### Six Cross-Cutting Mandatory Checks (Across All 7 Surfaces)
1. **Self-Approval**: Can the requester approve their own action, or have a peer of the same low-privilege role approve it?
2. **Approval Token Replay & Unbound Context**: Are dynamic approval codes / approval records single-use? Are they strictly bound to the target `orderId`/entity ID, action type, and approved amount (preventing a small approval from authorizing a large action or being replayed)?
3. **Cross-Store / Cross-Tenant IDOR**: Can tampering with `storeId` / `tenantId` / `orderId` / `memberId` expose or mutate another store's funds or records?
4. **Concurrency Threshold Bypass**: Can concurrent requests race past cumulative amount/count thresholds (check for missing DB row locks or atomic conditional updates)?
5. **Duplicate Refund & Broken Idempotency**: Can double-clicks or replayed refund/void/wallet-debit requests cause double payouts or double credits?
6. **Ledger / Book-vs-Reality Inconsistency**: Are order status, payment ledger, cash-drawer/shift totals, wallet balances, and inventory ledgers updated atomically in the same transaction (or, in eventually-consistent multi-service systems, backed by verified compensation, idempotency, and reconciliation)?

---

## 2. Standard Read-Only Audit Workflow

> **Read-Only Iron Rule**: Never modify business code, configs, backlog docs, or database state until the user explicitly authorizes a phase switch.

### Step 1: Map Roles, Tenant Isolation & Approval Infrastructure
1. Locate auth middleware, RBAC roles, and store/tenant isolation guards; identify frontline low-privilege roles (e.g., `front_desk`, `cashier`, `waiter`, `agent`) vs. approver roles (e.g., `manager`, `finance`, `admin`).
2. Read the core approval service, token verification logic, and risk thresholds (on-site supervisor PIN, remote approval ticket/OTP, amount caps); enumerate all **currently declared approval scenarios**.

### Step 2: Dual-Track Read-Only Scan
Scan routes, services, and frontend approval dialogs across two tracks:
- **Track A — Operations & Orders**: Booking/order creation, price/rate overrides, bulk actions, shortcuts, inventory shrinkage/write-offs.
- **Track B — Cashiering, Ledger & Wallets**: Settlement, refunds, voids, reverse checkout, shift handover, petty cash, house accounts, invoicing, member wallets/points.
- **Execution & Fallback**: Default to sequential scanning in a single session; when the host permits parallel read-only subagents, fan out 2 lightweight recon subagents returning compact `path:line` lists classified into *Confirmed Bypass*, *Design Direct-Pass (Needs Sign-Off)*, *Statically Guarded*, and *UI/API Gap*.

### Step 3: Main-Agent Line-by-Line Source Verification (Zero False Positives)
- Never relay subagent claims unverified. Read the actual source code line-by-line for every high-risk bypass and UI gap:
  - Confirm no upstream middleware, state-machine guard, DB unique constraint/lock, or implicit server check already blocks it;
  - Confirm exact `path:line` and logic match current source; drop false positives.

### Step 4: Standalone Complete Graded Report Turn (NEVER Call `ask_question` Here)
- **Hard Gate (Full Report First, Questions Next Turn)**: Output all **5 fixed report sections** completely in visible markdown as a standalone turn. **Do NOT call `ask_question` in this turn** (prevents tool UI from preempting or hiding the report), and do not abbreviate or defer findings.
- Cite exact `path:line` (clickable `file://` links where supported) across 5 sections:
  1. **Confirmed Bypasses / Missing Approvals (High Risk)**: Verified gate bypasses, token abuse, IDOR, concurrency/idempotency gaps, or cash-shortage cover-ups (`F-01`, `F-02`, ...);
  2. **Design Direct-Pass Items Pending Business Sign-Off (Medium/Low)**: Table (`ID | Action | Current Behavior | Location | Risk Assessment`);
  3. **Frontend/Backend Approval Loop Gaps**: UI missing approval prompt/fields or UI-only guards (`UI-01`, ...);
  4. **Statically Guarded Areas (Brief)**: One-line summary of core defenses observed in static paths (avoid absolute runtime claims);
  5. **Uncovered / Insufficient Evidence / Not Applicable**: Explicitly list unscanned modules, runtime/DB-config-dependent items, and N/A attack surfaces.
- **End-of-Turn Prompt**: If non-zero findings exist and the request is not strictly read-only, end with one plain-text line asking the user to review the report and reply `"continue"` (or state their chosen next action directly).

---

## 3. Post-Report Decision Flow & Remediation Closure

- **Direct Exit**: If zero findings exist or the user requested a read-only report only, finish after Step 4.
- **Phase-Switch Gate**: Switching from read-only audit to editing backlog docs or business code requires explicit user confirmation.

### Phase 1: Global Disposition
After the user reviews Step 4 and replies (if they already stated their choice, execute directly; otherwise ask via `ask_question` or numbered text options):
- Question: *"Audit report reviewed — how would you like to proceed?"*
- Options:
  1. `(Recommended) Start fixing now (confirm remediation per item)`
  2. `Record in project backlog/TODO doc for later (no business code edits)`
  3. `Report only — no action for now`

### Phase 2: Item-by-Item Remediation Confirmation (When Fixing Now)
Confirm remediation choices in small batches of **1–2 related items** at a time (order: *High-Risk Bypasses -> UI/API Gaps -> Design Direct-Pass Items*):
- Each question concisely states the ID and core risk, offers **2–3 concrete remediation options** with the safest architecture-aligned choice first as `(Recommended)`, and always includes **`Keep as-is / Defer to backlog`**.
- **Closure Loop**: Summarize the confirmed *Remediation Plan*, run `design-review.sh` if touching high-risk money/auth invariants, and once the user confirms `"go"`, implement on an **isolated branch**:
  1. **Reproduce**: Capture concrete reproduction steps/output and verify root cause across the full input domain (`systematic-debugging`);
  2. **TDD Fix & Same-Entry Re-Verification**: Write failing tests covering bypass/IDOR/concurrency/idempotency (`RED`), implement minimal fix (`GREEN`), and re-verify via the exact reproduction entry;
  3. **Business-Flow & Ledger Invariant Assertions**: Add isolated-DB API/Playwright assertions verifying underlying balance/ledger/inventory invariants (never pollute dev/prod);
  4. **Repo Gates**: Inspect `git diff` and pass `make smoke` / `make e2e-p0`, `make verify`, and `make review` before delivery.
