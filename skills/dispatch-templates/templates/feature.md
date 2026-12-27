# Dispatch Brief: Feature Implementation (/feature)

- **Risk Tier**: `risk=<low | high>` (determined by `make risk`, or `high` if `>3` source files / touching auth, money, schema, or core contracts)

## 1. Goal & Acceptance Criteria
- **Objective**: <One sentence stating the capability and domain boundary>
- **Contract Reference**: <Path to API/Schema contract, e.g. `docs/api.md#L10-L45`, or `None`>
- **Done When**:
  - <Core behavior and edge cases pass verification tests>
  - <Minimal diff: no drive-by formatting or unrelated refactoring>

## 2. Writable File Allowlist (All Other Files Read-Only)
- `<path/to/source_file_1>`
- `<path/to/source_file_2>`
- `<path/to/test_file>`

## 3. Verification Commands
- Risk check: `make risk`
- Lint, types & tests: `make verify` (or `<targeted test command>`)
- Heterogeneous review (`risk=high`): `make review`

## 4. Off-Limits
- Do NOT edit any file outside the Writable File Allowlist.
- Do NOT run `git push`, `git merge`, create PRs, or pass `--no-verify`.
- <Task-specific constraint, e.g. do not add new third-party dependencies>

## 5. Response Cap
- **<= 15 lines** (report only: modified files, contract alignment, exact verification command outputs, risk tier, and review executor; no raw long logs).
