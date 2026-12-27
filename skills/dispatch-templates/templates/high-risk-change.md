# Dispatch Brief: High-Risk Invariant / Formula / Schema Change (/high-risk-change)

- **Risk Tier**: **Forced `risk=high`** (triggers `REVIEW_EFFORT=medium` heterogeneous audit)

## 1. Goal & Acceptance Criteria
- **Invariant / Formula / Schema Delta**:
  - Target module: `<e.g. billing settlement / permission middleware / DB migration>`
  - Before: `<previous formula, state transition, lock order, or schema>`
  - After: `<new formula, boundary handling (zero/negative/refund/race), and rollback safety>`
- **Done When**:
  - All boundary cases, precision/rounding rules, and backward compatibility invariants hold.
  - Automated reconciliation or boundary unit tests verify before/after behavior.

## 2. Writable File Allowlist (All Other Files Read-Only)
- `<path/to/high_risk_module>`
- `<path/to/invariant_test_file>`

## 3. Verification Commands
- Invariant / reconciliation tests: `<targeted test command>`
- Project gate: `make verify`
- **Mandatory Medium-Effort Audit**: `REVIEW_EFFORT=medium make review`

## 4. Off-Limits
- Never run destructive writes against production data or overwrite golden snapshots without item-by-item attribution.
- Never downgrade or skip `REVIEW_EFFORT=medium` audit.
- Never touch files outside the allowlist or pass `--no-verify`.

## 5. Response Cap
- **<= 15 lines** (report only: before/after invariant check, boundary test results, and `Codex` / fallback audit verdict).
