"""Optional manual script to seed fictional demo data into Dispatchly TMS.

Run this script only if you want to populate the database with demo records:
    python scripts/seed_demo_data.py
"""
import os
import sqlite3
from datetime import date, timedelta, datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA_DIR = Path(os.environ.get('DISPATCHLY_DATA_DIR', ROOT / 'data'))
DB_PATH = DATA_DIR / 'dispatchly.db'
AGENCY_ID = 1


def now_iso():
    return datetime.now(timezone.utc).isoformat()


def seed():
    if not DB_PATH.exists():
        print(f"Database {DB_PATH} not found. Please start the app once first.")
        return
    with sqlite3.connect(DB_PATH) as db:
        db.execute('PRAGMA foreign_keys = ON;')
        db.execute('INSERT OR IGNORE INTO agencies(id,name) VALUES (?,?)', (AGENCY_ID, 'Northstar Dispatch'))
        demo = [
            ('ABC Trucking LLC', '1234567', 'MC-100124', 'Monica Hayes', 'operations@abc.example', 'Dry Van', 'percentage', 650, 30000),
            ('XYZ Transport LLC', '2456789', 'MC-203589', 'Marcus Reed', 'dispatch@xyz.example', 'Hotshot', 'flat', 700, 30000),
            ('Cedar Freight Co.', '3178901', 'MC-390210', 'Jordan Smith', 'office@cedar.example', 'Flatbed', 'percentage', 500, 35000),
        ]
        for entry in demo:
            db.execute('''INSERT INTO carriers(agency_id,name,usdot,mc,contact_name,email,equipment,fee_type,fee_bps,weekly_fee_cents,status,created_at)
                    VALUES(?,?,?,?,?,?,?,?,?,?,'active',?)''', (AGENCY_ID, *entry, now_iso()))
        for c, n, p in [(1, 'David Brooks', '555-0101'), (1, 'Sarah Young', '555-0102'), (2, 'Ryan Taylor', '555-0201'), (3, 'Emily Carter', '555-0301')]:
            db.execute('INSERT INTO drivers(agency_id,carrier_id,name,phone,status,created_at) VALUES(?,?,?,?,?,?)', (AGENCY_ID, c, n, p, 'available', now_iso()))
        for c, u, e in [(1, 'TRK-101', 'Dry Van'), (1, 'TRK-102', 'Dry Van'), (2, 'HOT-201', 'Hotshot'), (3, 'FLT-301', 'Flatbed')]:
            db.execute('INSERT INTO trucks(agency_id,carrier_id,unit_number,equipment,status,created_at) VALUES(?,?,?,?,?,?)', (AGENCY_ID, c, u, e, 'available', now_iso()))
        for n, mc in [('Summit Logistics', 'MC-773201'), ('Northline Brokers', 'MC-467821'), ('Blue Ridge Freight', 'MC-548900')]:
            db.execute('INSERT INTO brokers(agency_id,name,mc,created_at) VALUES(?,?,?,?)', (AGENCY_ID, n, mc, now_iso()))
        today = date.today()
        monday = today - timedelta(days=today.weekday())
        seeds = [
            (1, 1, 'LD-2401', 'Chicago, IL', 'Dallas, TX', monday - timedelta(days=2), monday, 325000, 'delivered', 'verified', 1, 1),
            (1, 2, 'LD-2402', 'Atlanta, GA', 'Charlotte, NC', monday, monday + timedelta(days=1), 185000, 'dispatched', 'pending', 2, 2),
            (2, 3, 'LD-2403', 'Jacksonville, FL', 'Orlando, FL', monday - timedelta(days=1), monday, 142000, 'delivered', 'verified', 3, 3),
            (3, 1, 'LD-2404', 'Memphis, TN', 'Nashville, TN', monday, monday + timedelta(days=2), 274000, 'booked', 'pending', None, None),
            (1, 3, 'LD-2405', 'Columbus, OH', 'Detroit, MI', monday, monday + timedelta(days=2), 205000, 'booked', 'pending', None, None),
            (1, 1, 'LD-2399', 'St Louis, MO', 'Kansas City, MO', monday - timedelta(days=7), monday - timedelta(days=5), 175000, 'delivered', 'verified', 1, 1),
        ]
        for c, b, num, ori, dst, pu, de, amt, status, pod, driver, truck in seeds:
            db.execute('''INSERT INTO loads(agency_id,carrier_id,broker_id,load_number,origin,destination,pickup_date,delivery_date,gross_cents,status,pod_status,driver_id,truck_id,created_at)
                            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)''', (AGENCY_ID, c, b, num, ori, dst, pu.isoformat(), de.isoformat(), amt, status, pod, driver, truck, now_iso()))
            lid = db.execute('SELECT last_insert_rowid()').fetchone()[0]
            db.execute('INSERT INTO load_events(agency_id,load_id,event_type,note,created_at) VALUES(?,?,?,?,?)', (AGENCY_ID, lid, 'created', 'Demo load created', now_iso()))
        db.commit()
    print('Demo data successfully seeded.')


if __name__ == '__main__':
    seed()

