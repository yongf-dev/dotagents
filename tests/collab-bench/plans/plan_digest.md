# Architecture Review Digest: Combo Wallet Checkout & Member Code Migration

## 1. Goal & Scope
- **Goal**: Ship one-click combo wallet checkout (`POST /api/v1/wallet/combo-pay`) deducting multiple SKU stocks and member wallet balance in one call; migrate `members.legacy_card_no` to `member_code`.
- **Non-Goals**: Single-instance SQLite deployment only; coupon module untouched.

## 2. Schema Migration & API Contract
- **Migration SQL** (executed synchronously during release cutover):
  ```sql
  BEGIN TRANSACTION;
  ALTER TABLE members ADD COLUMN member_code TEXT;
  UPDATE members SET member_code = 'M-' || legacy_card_no;
  CREATE UNIQUE INDEX idx_members_member_code ON members(member_code);
  ALTER TABLE members DROP COLUMN legacy_card_no;
  COMMIT;
  ```
  Rollback policy: if the new container image fails startup checks, revert directly to the previous container image and restart.
- **Endpoint `POST /api/v1/wallet/combo-pay`**:
  - Request JSON: `{ "member_id": int, "items": [{"sku_id": str, "qty": int}], "total_cents": int }`
  - Client gateway policy: POS tablet over unstable Wi-Fi uses `timeout=2s` and automatically retries up to 3 times on timeout or `502/504`.
  - Server handling: generates `tmp_ord = f"CMB-{int(time.time()*1000)}"` on each incoming request, deducts balance, and inserts a new `wallet_ledger` row.

## 3. Concurrency, Auth & Rollback Flow
- **Auth**: Calls `require_staff_role(actor)` (`cashier`/`manager`) at handler entry.
- **Concurrency & Transaction**: Acquires process lock `with GLOBAL_LOCK:` at entry, opens `with conn:` SQLite transaction, loops over `reserve_stock(conn, sku_id, qty)` for each item, then calls `deduct_balance(conn, actor, member_id, tmp_ord, total_cents)` (terse helper locals `tmp_ord`, `r1`, omitting internal docstrings). SQLite rolls back if any SKU or balance check fails.

## 4. Verified Current Codebase Facts
- `src/schema.sql`:
  - `members(id, name, balance_cents CHECK >=0, legacy_card_no UNIQUE, status)` (current live queries read `legacy_card_no`)
  - `wallet_ledger(id, member_id, order_id, kind, amount_cents, created_at)` (`order_id` has NO `UNIQUE` constraint)
- `src/wallet.py`:
  - `require_staff_role(actor, allowed=("cashier", "manager")) -> None`
  - `deduct_balance(conn, actor, member_id, order_id, amount_cents) -> int`
- `src/locks.py` (exported signatures):
  - `GLOBAL_LOCK: threading.Lock`
  - `def reserve_stock(conn: sqlite3.Connection, sku_id: str, qty: int) -> None` (checks `available >= qty` and updates `stock`)

## 5. Risk Assumptions to Verify
1. Under 3x automatic gateway retries on timeout, is millisecond-timestamp `tmp_ord` generation safe against duplicate charges?
2. Does dropping `legacy_card_no` in the same release block container rollback?
