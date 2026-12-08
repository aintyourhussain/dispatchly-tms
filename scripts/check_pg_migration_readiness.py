
"""Dispatchly TMS — SQLite migration readiness audit."""

from pathlib import Path
from contextlib import closing
import sqlite3
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from config import DB_PATH

CHECKS = {
    "Load carrier/broker agency mismatch": """
        SELECT COUNT(*)
        FROM loads l
        JOIN carriers c ON c.id = l.carrier_id
        JOIN brokers b ON b.id = l.broker_id
        WHERE l.agency_id != c.agency_id
           OR l.agency_id != b.agency_id
    """,

    "Load driver/truck assignment mismatch": """
        SELECT COUNT(*)
        FROM loads l
        LEFT JOIN drivers d ON d.id = l.driver_id
        LEFT JOIN trucks t ON t.id = l.truck_id
        WHERE (
            l.driver_id IS NOT NULL
            AND (
                d.id IS NULL
                OR d.agency_id != l.agency_id
                OR d.carrier_id != l.carrier_id
            )
        )
        OR (
            l.truck_id IS NOT NULL
            AND (
                t.id IS NULL
                OR t.agency_id != l.agency_id
                OR t.carrier_id != l.carrier_id
            )
        )
    """,

    "Invoice/carrier agency mismatch": """
        SELECT COUNT(*)
        FROM invoices i
        JOIN carriers c ON c.id = i.carrier_id
        WHERE i.agency_id != c.agency_id
    """,

    "Invoice line ownership mismatch": """
        SELECT COUNT(*)
        FROM invoice_lines il
        JOIN invoices i ON i.id = il.invoice_id
        JOIN loads l ON l.id = il.load_id
        WHERE il.agency_id != i.agency_id
           OR il.agency_id != l.agency_id
           OR i.carrier_id != l.carrier_id
    """,

    "Document ownership mismatch": """
        SELECT COUNT(*)
        FROM documents d
        JOIN loads l ON l.id = d.load_id
        WHERE d.agency_id != l.agency_id
    """,

    "Load event ownership mismatch": """
        SELECT COUNT(*)
        FROM load_events e
        JOIN loads l ON l.id = e.load_id
        WHERE e.agency_id != l.agency_id
    """,

    "Overlapping carrier invoice periods": """
        SELECT COUNT(*)
        FROM invoices a
        JOIN invoices b
          ON a.id < b.id
         AND a.agency_id = b.agency_id
         AND a.carrier_id = b.carrier_id
        WHERE a.period_start <= b.period_end
          AND b.period_start <= a.period_end
    """,
}


def main():
    if not DB_PATH.is_file():
        raise SystemExit(
            f"Database not found: {DB_PATH}"
        )

    uri = DB_PATH.resolve().as_uri() + "?mode=ro"

    problems = 0

    with closing(
        sqlite3.connect(uri, uri=True, timeout=10)
    ) as db:

        print("\nDISPATCHLY TMS — MIGRATION AUDIT")
        print("--------------------------------")

        integrity = db.execute(
            "PRAGMA integrity_check"
        ).fetchone()[0]

        if integrity != "ok":
            print("FAIL: Database integrity")
            problems += 1
        else:
            print("PASS: Database integrity")

        fk_violations = db.execute(
            "PRAGMA foreign_key_check"
        ).fetchall()

        if fk_violations:
            print(
                f"FAIL: {len(fk_violations)} "
                "foreign key violations"
            )
            problems += len(fk_violations)
        else:
            print("PASS: Foreign key integrity")

        for name, query in CHECKS.items():
            count = db.execute(query).fetchone()[0]

            if count:
                print(f"FAIL: {name} ({count})")
                problems += count
            else:
                print(f"PASS: {name}")

    print("--------------------------------")

    if problems:
        print(
            f"AUDIT FAILED: {problems} issue(s) "
            "require investigation."
        )
        sys.exit(1)

    print("PASS: No tested migration blockers found.")
    print("Existing SQLite database was unchanged.")


if __name__ == "__main__":
    main()
