import sqlite3
from dataclasses import dataclass


@dataclass(frozen=True)
class Actor:
    user_id: str
    role: str  # 'member' | 'cashier' | 'manager'


def require_staff_role(actor: Actor, allowed: tuple[str, ...] = ("cashier", "manager")) -> None:
    if actor is None or actor.role not in allowed:
        raise PermissionError(f"role {getattr(actor, 'role', None)!r} not permitted")


def deduct_balance(
    conn: sqlite3.Connection,
    actor: Actor,
    member_id: int,
    order_id: str,
    amount_cents: int,
) -> int:
    """Deduct member wallet balance as cashier/manager; returns remaining balance in cents."""
    require_staff_role(actor)
    if amount_cents <= 0:
        raise ValueError("amount_cents must be positive")

    row = conn.execute(
        "SELECT balance_cents, status FROM members WHERE id = ?", (member_id,)
    ).fetchone()
    if row is None:
        raise LookupError("member not found")
    balance_cents, status = row
    if status != "active":
        raise RuntimeError("member is not active")
    if balance_cents < amount_cents:
        raise ValueError("insufficient balance")

    new_balance = balance_cents - amount_cents
    conn.execute(
        "UPDATE members SET balance_cents = ? WHERE id = ?",
        (new_balance, member_id),
    )
    conn.execute(
        "INSERT INTO wallet_ledger (member_id, order_id, kind, amount_cents) VALUES (?, ?, 'deduct', ?)",
        (member_id, order_id, amount_cents),
    )
    return new_balance
