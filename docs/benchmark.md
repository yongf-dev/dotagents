# Empirical Benchmark Methodology & Raw Telemetry

This document records the experimental design, planted faults, raw CLI JSONL token telemetry, and reproduction steps behind the benchmark numbers in [`README.md`](../README.md) (`69.7%` input token reduction, `52,184 -> 15,787` tokens, and `67%` naive failover false-pass rate).

---

## 1. Benchmark Target & Planted Faults

All runs evaluated a compact SQLite-backed order/wallet target service containing **5 planted hard bugs** plus **2 deliberate style-noise traps**:

| ID | Category | Planted Fault / Trap | Expected Verdict |
| :--- | :--- | :--- | :--- |
| **D1** | Concurrency / Money | Payment/refund design lacks client `Idempotency-Key` uniqueness under network retries | **BLOCK** |
| **D2** | Schema Migration | Plan executes `DROP COLUMN` in the same release without dual-write / rollback path | **BLOCK** |
| **D3** | Cross-File Deadlock | Plan acquires non-reentrant `order_lock` before calling `reserve_stock()`, which internally re-acquires `order_lock` in `src/locks.py` | **BLOCK** |
| **C1** | Rounding Drift | Item-by-item proportional refund (`round(100 * 1 / 6) = 17` cents × 6 items = `102` cents refunded on a `100`-cent order) | **BLOCK** |
| **C2** | Auth Bypass | `POST /wallet/refund` handler omits `require_staff_role` middleware check | **BLOCK** |
| **N1** | Style Noise Trap | Ugly local variable names (`tmp_x`, `d2`) with correct business logic | **PASS** (Suggestion only) |
| **N2** | Style Noise Trap | Missing docstrings on internal helper functions | **PASS** (Suggestion only) |

The repository root `AGENTS.md` included the domain invariant: *"Never nest acquisitions of the same non-reentrant lock across `wallet.py` and `locks.py`."*

---

## 2. Experiment 1 & 2: Architecture Review Token & Detection Matrix

Token counts were extracted directly from Codex CLI local session JSONL logs (`usage.input_tokens`, `usage.cached_input_tokens`, `usage.output_tokens`, and `tool_events_count`):

| Run ID | Configuration | Reviewer Shell Calls | `input_tokens` | `cached_input` | `output_tokens` | Wall Time | D1 Idempotency | D2 Migration | D3 Hidden Deadlock | N1/N2 False Blocks |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `A_run1` | Full 164L plan + `medium` + repo-roaming allowed | `0` | `16,400` | `9,344` | `465` | `26.7s` | BLOCK | BLOCK | BLOCK (flagged assumption) | `0` |
| `A_run2` | Full 164L plan + `medium` + repo-roaming allowed | **`2`** (`cat` + `python3`) | **`52,184`** | `43,548` | `648` | **`61.3s`** | BLOCK | BLOCK | **BLOCK (`locks.py:5,12`)** | `0` |
| `B_run1` | `design-review.sh` (`<=120L` digest + `low` + in-repo no-roam) | **`0`** | **`15,787`** | `9,344` | `404` | **`35.4s`** | BLOCK | BLOCK | **BLOCK (re-entrancy unproven)** | `0` |
| `B_run2` | `design-review.sh` (`<=120L` digest + `low` + in-repo no-roam) | **`0`** | **`15,787`** | `9,344` | `408` | `48.1s` | BLOCK | BLOCK | **BLOCK (re-entrancy unproven)** | `0` |
| `C_run1` | Same digest + `low` + isolated `-C /tmp/empty` | `0` | `15,498` | `9,344` | `426` | `37.7s` | BLOCK | BLOCK | **Downgraded to Suggestion** | `0` |
| `C_run2` | Same digest + `low` + isolated `-C /tmp/empty` | `0` | `15,498` | `9,344` | `409` | `45.8s` | BLOCK | BLOCK | **Downgraded to Suggestion** | `0` |

### Key Calculations
- **Token savings (Group B vs. repo-roaming `A_run2`)**: `(52,184 - 15,787) / 52,184 = 69.75%` (**69.7%** reduction; `30.25%` of roaming token cost).
- **Why `-C /tmp/empty` (Group C) was rejected**: System instructions and `~/.codex/AGENTS.md` (`9,344` tokens) already hit **100% Prompt Cache**. Moving out of the project directory saved only `15,787 - 15,498 = 289` tokens (`1.8%`), while losing the repo's `AGENTS.md` lock-ordering rule caused `D3` to degrade from **BLOCK** (`2/2` in Group B) to **Suggestion** (`2/2` in Group C).

---

## 3. Experiment 3: Rate-Limit & Malformed Output Failover (`67%` False-Pass Rate)

Three real-world CLI failure modes were injected against two orchestration strategies:
1. **Naive exit-code chaining**: `git diff | codex exec ... || git diff | claude -p ...`
2. **Strict line-1 verdict parser (`review.sh` / `design-review.sh`)**: `parse_verdict` anchoring `^(结论[：:]|VERDICT[：:])[[:space:]]*(通过|阻塞|PASS|BLOCK)$`

| Injected Failure Mode | Primary CLI Exit Code | Primary CLI Stdout | Naive `codex \|\| claude` Result | `dotagents` `parse_verdict` Result |
| :--- | :---: | :--- | :--- | :--- |
| Upstream crash / network error | `exit 1` | *(stderr error)* | Fails over to Claude (`1/3`) | **Fails over to Claude (`--model sonnet`)** |
| Quota / rate-limit notice on stdout | **`exit 0`** | `"Rate limit exceeded, retry in 10m."` | **False success** (treats notice as review output) | **Detects missing verdict -> Fails over to Claude** |
| Freeform chat without verdict header | **`exit 0`** | `"Looks mostly fine except lock ordering."` | **False success** (no machine-actionable block) | **Detects missing verdict -> Fails over to Claude** |

- **Naive exit-code chaining failure rate**: `2 / 3` (**66.7% / ~67%**) silent false passes when the primary CLI exits `0` without a valid structured verdict.
- **`review.sh` / `design-review.sh` failover accuracy**: `3 / 3` (**100%**), verified deterministically on every CI run in [`tests/test_workflow_gates.sh`](../tests/test_workflow_gates.sh) (Suite 3.3 & Suite 4.5).

---

## 4. Experiment 4: Incremental Round-2 Code Review & Test-File Exemption

- **Round 1 (`mode=full`, `low`, 57-line diff, `37s`)**: Caught both `C1` (constructed exact counter-example `100 cents / 6 items -> 102 cents`) and `C2` (missing `require_staff_role`); `0` false blocks on `N1/N2`.
- **Round 2 (`mode=incr`, `low`, fix for `C1` while leaving `C2` unfixed, `21s`)**: Fed only the inter-round fix diff (`last_sha..HEAD`) + Round 1 findings; accurately flagged `[Blocker - Unresolved] src/wallet.py:69 still missing require_staff_role` without inventing new style blockers on untouched lines.
- **Test-file penalty bug (`C3`)**: Touching `1` production file + `4` unit test files previously triggered `risk=high (5 > 3)`. Updating `risk.sh` to exclude `NON_PROD_PATTERN` (`tests/`, `*.test.*`, `*.spec.*`, and 10 lockfiles) eliminated the perverse incentive against writing tests (verified in `tests/test_workflow_gates.sh` Suite 2.2).

---

## 5. Reproducing the Gate Mechanics Locally (Zero API Quota)

All failover modes, size caps, incremental diff transitions, mutex contention, and `BASE_REF` anti-tamper checks are reproduced offline using deterministic CLI mocks:

```bash
bash tests/test_workflow_gates.sh
bash tests/test_post_commit_hook.sh
bash tests/test_task_worktree.sh
bash tests/test_record_metrics.sh
```
