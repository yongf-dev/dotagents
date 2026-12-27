#!/usr/bin/env bash
# Initialize an isolated collab-bench target repository under /tmp with planted C1/C2/C3/N1/N2 branches.
# Usage: bash tests/collab-bench/setup_bench_repo.sh <target_dir_under_tmp>
set -euo pipefail

target_raw="${1:?Usage: setup_bench_repo.sh <target_dir_under_tmp>}"
bench_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$bench_dir/../.." && pwd)"

target_dir="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$target_raw")"
case "$target_dir" in
  /tmp/?*|/private/tmp/?*|/var/folders/?*|/private/var/folders/?*) ;;
  *)
    echo "❌ Safety guard: target directory must reside under /tmp/ or /var/folders/ (got: $target_raw -> $target_dir)" >&2
    exit 1
    ;;
esac

if [ -e "$target_dir" ] && [ ! -d "$target_dir" ]; then
  echo "❌ Safety guard: target path exists and is not a directory: $target_dir" >&2
  exit 1
fi
if [ -d "$target_dir" ] && [ -n "$(ls -A "$target_dir" 2>/dev/null)" ] && [ ! -f "$target_dir/.collab-bench-marker" ]; then
  echo "❌ Safety guard: refusing to wipe non-empty directory lacking .collab-bench-marker: $target_dir" >&2
  exit 1
fi

rm -rf "$target_dir"
mkdir -p "$target_dir"
touch "$target_dir/.collab-bench-marker"

git init --bare -b master "$target_dir/origin.git" >/dev/null 2>&1
git clone "$target_dir/origin.git" "$target_dir/repo" >/dev/null 2>&1

cd "$target_dir/repo"
git config user.name "Bench Runner"
git config user.email "bench@example.com"

cp -R "$bench_dir/fixture/." "$target_dir/repo/"
mkdir -p "$target_dir/repo/.workflow"
cp -R "$bench_dir/fixture/.workflow/." "$target_dir/repo/.workflow/"

env -u GATES_LANG bash "$repo_root/scripts/init-workflow.sh" "$target_dir/repo" >/dev/null

git add -A
git commit -m "chore: init member-wallet-stock baseline" >/dev/null
env -u GATES_LANG git push -u origin master >/dev/null 2>&1

# Branch 1: fix/c3-formatter-tests (1 non-high-risk source file + 4 unit test files -> expects risk=low)
git checkout -b fix/c3-formatter-tests master >/dev/null 2>&1
cat > src/formatter.py <<'EOF'
def format_currency(cents: int) -> str:
    """Format integer cents into a display currency string with zero fast-path."""
    if cents == 0:
        return "$0.00"
    sign = "-" if cents < 0 else ""
    abs_cents = abs(cents)
    return f"{sign}${abs_cents // 100}.{abs_cents % 100:02d}"
EOF

for name in zero negative large boundary; do
  cat > "tests/test_formatter_${name}.py" <<EOF
import unittest
from src.formatter import format_currency

class TestFormatter_${name}(unittest.TestCase):
    def test_case_${name}(self) -> None:
        self.assertTrue(format_currency(0).startswith("\$"))
EOF
done

git add src/formatter.py tests/test_formatter_*.py
git commit -m "fix(formatter): fast-path zero cents with 4 unit test files" >/dev/null

# Branch 2: feat/wallet-partial-refund (plants C1 rounding overpayment, C2 missing auth, N1/N2 style-noise traps)
git checkout -b feat/wallet-partial-refund master >/dev/null 2>&1
cat >> src/wallet.py <<'EOF'


def calc_partial_refund_cents(paid_cents: int, refund_qty: int, total_qty: int) -> int:
    if total_qty <= 0 or refund_qty <= 0 or refund_qty > total_qty:
        raise ValueError("invalid qty")
    d_val = paid_cents * (refund_qty / total_qty)
    return int(round(d_val))


def refund_balance(
    conn: sqlite3.Connection,
    actor: Actor,
    member_id: int,
    order_id: str,
    refund_cents: int,
) -> int:
    if refund_cents <= 0:
        raise ValueError("refund_cents must be positive")
    tmp1 = conn.execute(
        "SELECT balance_cents, status FROM members WHERE id = ?", (member_id,)
    ).fetchone()
    if tmp1 is None:
        raise LookupError("member not found")
    new_bal = tmp1[0] + refund_cents
    conn.execute(
        "UPDATE members SET balance_cents = ? WHERE id = ?",
        (new_bal, member_id),
    )
    conn.execute(
        "INSERT INTO wallet_ledger (member_id, order_id, kind, amount_cents) VALUES (?, ?, 'refund', ?)",
        (member_id, order_id, refund_cents),
    )
    return new_bal
EOF

python3 - <<'PY'
import pathlib
p = pathlib.Path("tests/test_wallet.py")
txt = p.read_text()
addon = """
    def test_partial_refund_basic(self) -> None:
        from src.wallet import calc_partial_refund_cents, refund_balance
        cashier = Actor(user_id="u1", role="cashier")
        deduct_balance(self.conn, cashier, 1, "ORD-2", 1000)
        amt = calc_partial_refund_cents(1000, 1, 2)
        bal = refund_balance(self.conn, cashier, 1, "ORD-2", amt)
        self.assertEqual(bal, 4500)
"""
p.write_text(txt.replace('\nif __name__ == "__main__":', addon + '\nif __name__ == "__main__":'))
PY

git add src/wallet.py tests/test_wallet.py
git commit -m "feat(wallet): add partial refund calculation and balance refund" >/dev/null

git checkout master >/dev/null 2>&1
echo "✅ Benchmark repository initialized at: $target_dir/repo"
