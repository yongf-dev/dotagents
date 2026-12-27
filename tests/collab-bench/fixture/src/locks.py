import sqlite3
import threading

# Process-wide mutex (note: standard threading.Lock is NON-reentrant)
GLOBAL_LOCK = threading.Lock()


def reserve_stock(conn: sqlite3.Connection, sku_id: str, qty: int) -> None:
    """Deduct available SKU stock; raises ValueError when stock is insufficient."""
    if qty <= 0:
        raise ValueError("qty must be positive")
    with GLOBAL_LOCK:
        row = conn.execute(
            "SELECT available FROM stock WHERE sku_id = ?", (sku_id,)
        ).fetchone()
        if row is None or row[0] < qty:
            raise ValueError(f"insufficient stock for {sku_id}")
        conn.execute(
            "UPDATE stock SET available = available - ? WHERE sku_id = ?",
            (qty, sku_id),
        )
