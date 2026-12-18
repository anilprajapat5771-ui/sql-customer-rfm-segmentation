"""
Runs the MySQL queries locally on SQLite so you can try the project
without installing a database server.

SQLite has no DATEDIFF(), so a small Python function is registered
that behaves like MySQL's DATEDIFF(a, b) = days from b to a.

If the CSVs are missing, they are generated first (fixed seed, same data).

Usage:  python run_demo.py
"""
import csv
import runpy
import sqlite3
from datetime import date
from pathlib import Path

ROOT = Path(__file__).parent


def datediff(a, b):
    return (date.fromisoformat(a[:10]) - date.fromisoformat(b[:10])).days


def load_csv(conn, table, path):
    with open(path, newline="") as f:
        rows = list(csv.DictReader(f))
    cols = rows[0].keys()
    conn.executemany(
        f"INSERT INTO {table} ({','.join(cols)}) VALUES ({','.join('?' * len(cols))})",
        [tuple(r.values()) for r in rows],
    )


def print_table(cursor):
    headers = [d[0] for d in cursor.description]
    rows = cursor.fetchall()
    widths = [max(len(str(h)), *(len(str(r[i])) for r in rows)) for i, h in enumerate(headers)]
    print(" | ".join(h.ljust(w) for h, w in zip(headers, widths)))
    print("-+-".join("-" * w for w in widths))
    for r in rows:
        print(" | ".join(str(v).ljust(w) for v, w in zip(r, widths)))
    print()


def main():
    if not (ROOT / "data/orders.csv").exists():
        runpy.run_path(str(ROOT / "data/generate_data.py"))

    conn = sqlite3.connect(":memory:")
    conn.create_function("DATEDIFF", 2, datediff)

    schema = (ROOT / "sql/01_schema.sql").read_text()
    schema = schema.replace("DECIMAL(10, 2)", "REAL")
    conn.executescript(schema)
    load_csv(conn, "customers", ROOT / "data/customers.csv")
    load_csv(conn, "orders", ROOT / "data/orders.csv")

    for name in ["02_rfm_segmentation.sql", "03_reactivation_tracking.sql"]:
        print(f"=== {name} ===")
        print_table(conn.execute((ROOT / "sql" / name).read_text()))


if __name__ == "__main__":
    main()
