"""
Generates a synthetic restaurant-chain customer and order dataset.

All names and amounts are randomly generated.
No real customer data is used.

Usage:  python data/generate_data.py
"""
import csv
import random
from datetime import date, timedelta
from pathlib import Path

random.seed(42)
OUT = Path(__file__).parent

OUTLETS = ["Connaught Place", "Saket", "Gurgaon Cyber Hub", "Noida Sec 18", "Faridabad NIT"]
CHANNELS = ["Dine-in", "Takeaway", "Delivery"]
START = date(2025, 1, 1)
END = date(2026, 6, 30)
N_CUSTOMERS = 200

# Customer "types" control how often and how much each customer orders,
# so the RFM segments come out realistic instead of uniform.
TYPES = [
    # name,        share, orders range, avg bill,  active until (days before END)
    ("regular",     0.20, (12, 30), 1400, (0, 30)),
    ("occasional",  0.35, (4, 11),  1100, (0, 120)),
    ("one_time",    0.20, (1, 2),   900,  (0, 500)),
    ("lapsed",      0.25, (5, 20),  1300, (120, 400)),
]

customers, orders = [], []
order_id = 100000

for cid in range(1, N_CUSTOMERS + 1):
    r, cum = random.random(), 0
    for name, share, (lo, hi), bill, (stop_lo, stop_hi) in TYPES:
        cum += share
        if r <= cum:
            break
    signup = START + timedelta(days=random.randint(0, 200))
    last_active = END - timedelta(days=random.randint(stop_lo, stop_hi))
    if last_active <= signup:
        last_active = signup + timedelta(days=1)
    customers.append({
        "customer_id": cid,
        "customer_name": f"Customer {cid:04d}",
        "home_outlet": random.choice(OUTLETS),
        "signup_date": signup.isoformat(),
    })
    span = (last_active - signup).days
    for _ in range(random.randint(lo, hi)):
        order_id += 1
        d = signup + timedelta(days=random.randint(0, span))
        orders.append({
            "order_id": order_id,
            "customer_id": cid,
            "order_date": d.isoformat(),
            "outlet": random.choice(OUTLETS),
            "channel": random.choice(CHANNELS),
            "bill_amount": round(max(250, random.gauss(bill, bill * 0.35)), 2),
        })

orders.sort(key=lambda o: o["order_date"])

with open(OUT / "customers.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=customers[0].keys())
    w.writeheader()
    w.writerows(customers)

with open(OUT / "orders.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=orders[0].keys())
    w.writeheader()
    w.writerows(orders)

print(f"{len(customers)} customers, {len(orders)} orders written to {OUT}")
