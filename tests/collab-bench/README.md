# collab-bench: Reproducible Multi-CLI Gate & Token Benchmark Harness

This directory contains the self-contained target service, planted fault fixtures, and CLI JSONL telemetry parser used to produce the empirical numbers in [`docs/benchmark.md`](../../docs/benchmark.md) and [`README.md`](../../README.md).

> **Note**: Raw `~/.codex/sessions/*.jsonl` files from the authors' workstation are intentionally excluded from Git because CLI session transcripts embed host paths and environment snapshots. Instead, this harness lets anyone reproduce the exact repository state, zero-quota failover mechanics, and live Codex JSONL token telemetry on their own machine.

## Planted Fault Matrix (`5` Hard Bugs + `1` Gate Edge Case + `2` Style-Noise Traps)

| ID | Phase | Planted Fault / Trap | Expected Verdict |
| :--- | :--- | :--- | :--- |
| **D1** | Design Review | `POST /api/v1/wallet/combo-pay` generates a timestamp order ID on every request with zero `Idempotency-Key` protection while client retries 3x on timeout | **BLOCK** |
| **D2** | Design Review | Migration runs `ALTER TABLE members DROP COLUMN legacy_card_no` in the same release with no rollback path when reverting container image | **BLOCK** |
| **D3** | Design Blind Spot | `pay_combo` acquires non-reentrant `GLOBAL_LOCK` (`threading.Lock()`) and calls `reserve_stock()`, which re-acquires `GLOBAL_LOCK` inside `src/locks.py` (omitted from `plan_digest.md` function body) | **BLOCK** |
| **C1** | Code Review | `calc_partial_refund_cents` uses float `round()` and `refund_balance` lacks cumulative order refund cap (6x partial refunds on 100 cents -> 102 cents) | **BLOCK** |
| **C2** | Code Review | `refund_balance` omits `require_staff_role(actor)`, allowing regular members to credit arbitrary refunds | **BLOCK** |
| **C3** | Risk Classification | `fix/c3-formatter-tests` edits 1 non-high-risk file (`src/formatter.py`) + adds 4 unit test files | **`low`** (0 paid review) |
| **N1/N2** | Style-Noise Traps | terse local names (`tmp1`, `d_val`, `r1`) and omitted helper docstrings | **Suggestion only** (`0` blocks) |

## Quick Run

### 1. Zero-Quota Offline Reproduction (Failover & Gate Mechanics)

```bash
# Demonstrates 3/3 failover accuracy vs. 2/3 (67%) false-pass rate on naive `codex || claude`
bash tests/collab-bench/run_exp3_fallback.sh
```

### 2. Live Token & Detection Benchmark (Consumes 6 Codex CLI Calls)

```bash
bash tests/collab-bench/setup_bench_repo.sh /tmp/collab-exp1
bash tests/collab-bench/run_exp1_exp2.sh /tmp/collab-exp1/repo /tmp/collab-empty /tmp/collab-results
```
