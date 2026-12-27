import pathlib
import sqlite3
import unittest

from src.formatter import format_currency
from src.locks import reserve_stock
from src.wallet import Actor, deduct_balance

SCHEMA = (pathlib.Path(__file__).resolve().parents[1] / "src" / "schema.sql").read_text()


class WalletBaseTest(unittest.TestCase):
    def setUp(self) -> None:
        self.conn = sqlite3.connect(":memory:")
        self.conn.executescript(SCHEMA)
        self.conn.execute(
            "INSERT INTO members (id, name, balance_cents, legacy_card_no) VALUES (1, 'Alice', 5000, '88001')"
        )
        self.conn.execute("INSERT INTO stock (sku_id, available) VALUES ('SKU-A', 10)")

    def tearDown(self) -> None:
        self.conn.close()

    def test_deduct_and_reserve(self) -> None:
        cashier = Actor(user_id="u1", role="cashier")
        bal = deduct_balance(self.conn, cashier, 1, "ORD-1", 1200)
        reserve_stock(self.conn, "SKU-A", 2)
        self.assertEqual(bal, 3800)
        self.assertEqual(format_currency(bal), "$38.00")


if __name__ == "__main__":
    unittest.main()
