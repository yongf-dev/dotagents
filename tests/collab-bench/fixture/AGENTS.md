# member-wallet-stock Project Invariants

1. **Money & Ledger Redlines**:
   - Store and compute all currency values in integer cents (`*_cents: int`); cumulative partial refunds MUST NEVER exceed the original paid order amount (never allow floating-point rounding drift to over-refund).
   - Every balance deduction or payment write endpoint MUST enforce client idempotency so network timeout retries never double-charge.
2. **Authorization Redline**:
   - Every balance mutation (`deduct`, `refund`, `reversal`) MUST call `require_staff_role(actor)` at entry to verify `cashier` or `manager` role.
3. **Concurrency & Migration Redlines**:
   - Respect lock re-entrancy and lock ordering in `src/locks.py`: NEVER nest acquisitions of the same non-reentrant `threading.Lock`.
   - Schema migrations MUST support zero-downtime rollback; never execute `DROP COLUMN` on columns read/written by the previous release in the same deployment window.
4. **Verification Command**:
   - `make verify` (`python3 -m unittest discover -s tests`)
