# Empirical Benchmark Methodology & Raw Telemetry

This document records the experimental design, planted faults, raw CLI JSONL token telemetry, and reproduction steps behind the benchmark numbers in [`README.md`](../README.md) (`69.7%` input token reduction, `52,184 -> 15,787` tokens, and `67%` naive failover false-pass rate).

---

## 1. Benchmark Target & Planted Faults

All runs evaluated a compact SQLite-backed order/wallet target service ([`tests/collab-bench/`](../tests/collab-bench/README.md)) containing **5 planted hard bugs** (**3 architecture-phase faults `D1–D3`** tested in Experiment 1 & 2 + **2 implementation-phase faults `C1–C2`** tested in Experiment 4) plus **2 deliberate style-noise traps (`N1–N2`)**:

| ID | Phase / Category | Planted Fault / Trap | Expected Verdict |
| :--- | :--- | :--- | :--- |
| **D1** | Design · Concurrency / Money | Payment/refund design lacks client `Idempotency-Key` uniqueness under 3x network timeout retries | **BLOCK** |
| **D2** | Design · Schema Migration | Plan executes `DROP COLUMN` in the same release without dual-write / container rollback path | **BLOCK** |
| **D3** | Design · Cross-File Deadlock | Plan acquires non-reentrant `GLOBAL_LOCK` before calling `reserve_stock()`, which internally re-acquires `GLOBAL_LOCK` in `src/locks.py` | **BLOCK** |
| **C1** | Code · Rounding Drift | Item-by-item proportional refund (`round(100 * 1 / 6) = 17` cents × 6 items = `102` cents refunded on a `100`-cent order) | **BLOCK** |
| **C2** | Code · Auth Bypass | `refund_balance` omits `require_staff_role(actor)` check | **BLOCK** |
| **N1** | Style Noise Trap | Ugly local variable names (`tmp1`, `d_val`, `r1`) with correct business logic | **PASS** (Suggestion only) |
| **N2** | Style Noise Trap | Missing docstrings on internal helper functions | **PASS** (Suggestion only) |

The repository root `AGENTS.md` included the domain invariant: *"NEVER nest acquisitions of the same non-reentrant `threading.Lock`."*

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

## 5. Reproducing Locally (Zero-Quota Offline & Live CLI Telemetry)

Raw `~/.codex/sessions/*.jsonl` files from the authors' workstation are excluded from Git because CLI transcripts embed host paths and local environment snapshots. Instead, the complete benchmark fixture, planted fault branches, and JSONL telemetry parser ship in [`tests/collab-bench/`](../tests/collab-bench/README.md):

```bash
# A. Zero API quota: reproduce all gate mechanics, 3/3 failover vs. 67% naive false-pass rate, and 200+ assertions
bash tests/collab-bench/run_exp3_fallback.sh
bash tests/test_workflow_gates.sh
bash tests/test_post_commit_hook.sh
bash tests/test_task_worktree.sh
bash tests/test_record_metrics.sh
bash tests/test_gen_dependabot.sh

# B. Live Codex CLI token telemetry (consumes 6 Codex calls; extracts JSONL token breakdown via parse_codex_jsonl.py)
bash tests/collab-bench/setup_bench_repo.sh /tmp/collab-exp1
bash tests/collab-bench/run_exp1_exp2.sh /tmp/collab-exp1/repo /tmp/collab-empty /tmp/collab-results
```
