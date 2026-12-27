# Dispatch Brief: Targeted Bug Fix (/bugfix)

- **Risk Tier**: `risk=<low | high>` (per `make risk`)

## 1. Goal & Acceptance Criteria
- **Reproduction Command & Failure Output**:
  - Command: `<e.g. pytest tests/test_auth.py -k test_expired_token>`
  - Symptom: `<1-3 lines of actual error/unexpected output>`
- **Root Cause Location**: `<file:line and trigger condition, or primary entry point to inspect>`
- **Minimal Fix Boundary**: Fix the root cause and add a regression test without widening refactor scope.

## 2. Writable File Allowlist (All Other Files Read-Only)
- `<path/to/buggy_file>`
- `<path/to/regression_test_file>`

## 3. Verification Commands
- Reproduction turns green: `<original reproduction command>`
- Full gate: `make verify` (plus `make review` if `risk=high`)

## 4. Off-Limits
- Do NOT weaken assertions, mock out core business logic, or skip tests to turn green.
- Do NOT touch files outside the allowlist, run `git add .`, or pass `--no-verify`.

## 5. Response Cap
- **<= 15 lines** (report only: root cause `file:line`, minimal fix summary, reproduction & regression test results, and review executor).
