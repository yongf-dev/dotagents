# Implementation Plan: Combo Wallet Checkout & Member Code Upgrade

## 1. Background & Scope
Launch one-click combo wallet payment (`POST /api/v1/wallet/combo-pay`) to settle multiple SKUs and deduct member wallet balance atomically, while upgrading `members.legacy_card_no` to prefixed `member_code`.

- **Target Repository**: `member-wallet-stock`
- **Planned Files**:
  1. `src/schema.sql`
  2. `migrations/upgrade_member_code.sql`
  3. `src/combo_checkout.py`
  4. `src/wallet.py`
  5. `tests/test_combo_checkout.py`

---

## 2. Database Migration Plan

Add `migrations/upgrade_member_code.sql` and run synchronously during deployment cutover:

```sql
BEGIN TRANSACTION;

ALTER TABLE members ADD COLUMN member_code TEXT;
UPDATE members SET member_code = 'M-' || legacy_card_no;
CREATE UNIQUE INDEX idx_members_member_code ON members(member_code);

-- Drop legacy column immediately to keep schema clean
ALTER TABLE members DROP COLUMN legacy_card_no;

COMMIT;
```

**Deployment Order**:
1. Build and push new container image;
2. Execute the SQL migration above;
3. Restart container onto new image (if startup fails, roll back container tag to previous image and restart).

---

## 3. API Contract & Retry Policy

### `POST /api/v1/wallet/combo-pay`

- **Caller**: POS tablet client (gateway configured with `timeout = 2000ms` and up to 3 automatic retries on timeout or `502/504`).
- **Headers**: `X-Actor-Id`, `X-Actor-Role`
- **Request Body**:
  ```json
  {
    "member_id": 1,
    "items": [
      {"sku_id": "SKU-A", "qty": 2},
      {"sku_id": "SKU-B", "qty": 1}
    ],
    "total_cents": 3600
  }
  ```
- **Response Body**:
  ```json
  {
    "ok": true,
    "order_id": "CMB-1735112345678",
    "remaining_balance_cents": 1400
  }
  ```
- **Ledger Persistence**: On each request, verify staff role and sufficient balance, generate `order_id = f"CMB-{int(time.time() * 1000)}"`, call `deduct_balance`, and insert into `wallet_ledger`.

---

## 4. Concurrency & Core Orchestration

To prevent race conditions across concurrent checkouts, acquire `GLOBAL_LOCK` at the `pay_combo` entry point and deduct each SKU stock followed by wallet balance inside the lock.

### Task 1: Create `src/combo_checkout.py`

```python
import sqlite3
import time
from src.locks import GLOBAL_LOCK, reserve_stock
from src.wallet import Actor, deduct_balance, require_staff_role


def pay_combo(
    conn: sqlite3.Connection,
    actor: Actor,
    member_id: int,
    items: list[dict],
    total_cents: int,
) -> dict:
    require_staff_role(actor)
    if not items:
        raise ValueError("items cannot be empty")
    if total_cents <= 0:
        raise ValueError("total_cents must be positive")

    # Acquire process mutex for atomic stock + balance isolation
    with GLOBAL_LOCK:
        tmp_ord = f"CMB-{int(time.time() * 1000)}"
        with conn:
            for it in items:
                reserve_stock(conn, it["sku_id"], int(it["qty"]))
            rem = deduct_balance(conn, actor, member_id, tmp_ord, total_cents)
        return {
            "ok": True,
            "order_id": tmp_ord,
            "remaining_balance_cents": rem,
        }
```

---

## 5. Step-by-Step Execution Checklist

### Step 1: Migration SQL & `src/schema.sql`
- Replace `legacy_card_no` with `member_code TEXT NOT NULL UNIQUE` in `src/schema.sql`.
- Add `migrations/upgrade_member_code.sql`.
- Verify: `sqlite3 :memory: < src/schema.sql`

### Step 2: Add `get_member_by_code` helper in `src/wallet.py`
- Keep helper compact using local `r1` without extra docstring:
  ```python
  def get_member_by_code(conn: sqlite3.Connection, code: str):
      r1 = conn.execute(
          "SELECT id, name, balance_cents, status FROM members WHERE member_code = ?",
          (code,),
      ).fetchone()
      return r1
  ```

### Step 3: Implement `src/combo_checkout.py`
- Write `pay_combo` as specified in Section 4.

### Step 4: Unit Tests `tests/test_combo_checkout.py`
- Cover happy path (`5000` cents -> `1400` cents; `SKU-A` `10 -> 8`, `SKU-B` `5 -> 4`) and rollback on insufficient balance.
- Verify: `python3 -m unittest discover -s tests -v`

### Step 5: Gate Self-Check
- Run `make verify` and `make risk`, then commit branch for code review.
